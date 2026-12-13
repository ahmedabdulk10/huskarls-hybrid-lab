#Requires -RunAsAdministrator
<#
  07-New-LabFileServer.ps1
  FS01: static IP, domain join into the Servers OU, File Server and FSRM roles,
  five shares with AGDLP NTFS permissions and access based enumeration.
  Safe to run twice.
#>

# ---- Section 1: Settings ----
$ErrorActionPreference = 'Stop'
$VMName     = 'FS01'
$IP         = '192.168.100.20'
$Prefix     = 24
$Gateway    = '192.168.100.1'
$Dns        = '192.168.100.10', '192.168.100.11'
$DomainName = 'ad.huskarls.football'
$ServersOU  = 'OU=Servers,OU=Huskarls,DC=ad,DC=huskarls,DC=football'
$Shares     = 'FootballOps', 'Medical', 'Scouting', 'Coaching', 'TeamShared'

$LocalCred  = Import-Clixml 'C:\Lab\secrets\LabAdmin.xml'
$DomainCred = [pscredential]::new('HUSKARLS\Administrator', $LocalCred.Password)

$Cred = $LocalCred
try { Invoke-Command -VMName $VMName -Credential $DomainCred -ScriptBlock { $true } | Out-Null; $Cred = $DomainCred } catch { }

# ---- Section 2: Static IP, DNS pointing at both DCs ----
Invoke-Command -VMName $VMName -Credential $Cred -ArgumentList $IP, $Prefix, $Gateway, (, $Dns) -ScriptBlock {
    param($IP, $Prefix, $Gateway, $Dns)
    $nic = Get-NetAdapter | Where-Object Status -eq 'Up' | Select-Object -First 1
    # SilentlyContinue: the adapter may have no IPv4 address at all yet, and that is fine
    $current = Get-NetIPAddress -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue
    if ($current.IPAddress -notcontains $IP) {
        Set-NetIPInterface -InterfaceIndex $nic.ifIndex -Dhcp Disabled
        $current | Remove-NetIPAddress -Confirm:$false
        New-NetIPAddress -InterfaceIndex $nic.ifIndex -IPAddress $IP -PrefixLength $Prefix -DefaultGateway $Gateway | Out-Null
    }
    Set-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -ServerAddresses $Dns
}
Write-Host "Static IP $IP set on $VMName" -ForegroundColor Green

# ---- Section 3: Join the domain, straight into the Servers OU ----
$joined = Invoke-Command -VMName $VMName -Credential $Cred -ScriptBlock { (Get-CimInstance Win32_ComputerSystem).PartOfDomain }
if (-not $joined) {
    Invoke-Command -VMName $VMName -Credential $LocalCred -ArgumentList $DomainName, $DomainCred, $ServersOU -ScriptBlock {
        param($DomainName, $DomainCred, $ServersOU)
        Add-Computer -DomainName $DomainName -Credential $DomainCred -OUPath $ServersOU -WarningAction SilentlyContinue
    }
    Restart-VM -Name $VMName -Force -Wait -For Heartbeat
    Write-Host "$VMName joined $DomainName" -ForegroundColor Green
} else {
    Write-Host "$VMName is already domain joined, skipping" -ForegroundColor Yellow
}

# Wait until a domain account can sign in to FS01
$deadline = (Get-Date).AddMinutes(10)
do {
    Start-Sleep -Seconds 10
    $up = try { Invoke-Command -VMName $VMName -Credential $DomainCred -ScriptBlock { $true } } catch { $false }
} until ($up -or (Get-Date) -gt $deadline)
if (-not $up) { throw 'Could not sign in to FS01 with the domain account.' }

# ---- Sections 4 to 6 run inside FS01 ----
Invoke-Command -VMName $VMName -Credential $DomainCred -ArgumentList (, $Shares) -ScriptBlock {
    param($Shares)
    $ErrorActionPreference = 'Stop'

    # ---- Section 4: Roles ----
    Install-WindowsFeature -Name FS-FileServer, FS-Resource-Manager -IncludeManagementTools | Out-Null

    foreach ($share in $Shares) {
        $path = "C:\Shares\$share"
        New-Item -ItemType Directory -Path $path -Force | Out-Null

        # ---- Section 5: NTFS permissions (the real access control) ----
        # Remove inherited permissions, then grant only: SYSTEM, Administrators, and the two DL groups
        icacls $path /inheritance:r /grant 'SYSTEM:(OI)(CI)F' 'BUILTIN\Administrators:(OI)(CI)F' `
            "HUSKARLS\DL_${share}_RW:(OI)(CI)M" "HUSKARLS\DL_${share}_RO:(OI)(CI)RX" | Out-Null
        if ($LASTEXITCODE) { throw "icacls failed on $path" }

        # ---- Section 6: The share, with access based enumeration ----
        if (-not (Get-SmbShare -Name $share -ErrorAction SilentlyContinue)) {
            New-SmbShare -Name $share -Path $path -FullAccess 'BUILTIN\Administrators' -ChangeAccess 'Authenticated Users' `
                -FolderEnumerationMode AccessBased | Out-Null
        }

        # A soft 5GB quota (reports only, never blocks) so there is something to see in FSRM
        if (-not (Get-FsrmQuota -Path $path -ErrorAction SilentlyContinue)) { New-FsrmQuota -Path $path -Size 5GB -SoftLimit | Out-Null }

        # A sample file for the sign in demos
        if (-not (Test-Path "$path\Welcome.txt")) { Set-Content "$path\Welcome.txt" "This is the $share share." }
    }

    # Separation of duties: coaches are explicitly denied on Medical, even if someone adds them to a Medical group by mistake
    # Remove any earlier copy of the deny first, so a second run does not stack duplicates
    icacls 'C:\Shares\Medical' /remove:d 'HUSKARLS\GG_Coaching' | Out-Null
    icacls 'C:\Shares\Medical' /deny 'HUSKARLS\GG_Coaching:(OI)(CI)F' | Out-Null
}

# ---- Section 6b: Clean up the DHCP leftovers so FS01 can register its own DNS record ----
# Before it had a static IP, FS01 took a DHCP lease and DHCP registered a record for it.
# That record is owned by the DHCP service account, so secure updates refuse FS01's own registration.
Invoke-Command -VMName 'DC01' -Credential $DomainCred -ArgumentList $IP -ScriptBlock {
    param($IP)
    $zone  = 'ad.huskarls.football'
    $stale = Get-DnsServerResourceRecord -ZoneName $zone -Name 'FS01' -RRType A -ErrorAction SilentlyContinue |
             Where-Object { "$($_.RecordData.IPv4Address)" -ne $IP }
    foreach ($record in $stale) {
        $oldIP = "$($record.RecordData.IPv4Address)"
        Remove-DnsServerResourceRecord -ZoneName $zone -InputObject $record -Force
        # The matching PTR record may not exist, so a failure here is fine
        try { Remove-DnsServerResourceRecord -ZoneName '100.168.192.in-addr.arpa' -Name $oldIP.Split('.')[-1] -RRType Ptr -Force -ErrorAction Stop } catch { }
        Get-DhcpServerv4Lease -IPAddress $oldIP -ErrorAction SilentlyContinue | Remove-DhcpServerv4Lease
        Write-Host "Removed stale FS01 record and lease for $oldIP"
    }
}
Invoke-Command -VMName $VMName -Credential $DomainCred -ScriptBlock { Register-DnsClient }
Write-Host 'Roles, folders, permissions and shares configured' -ForegroundColor Green

# ---- Section 7: Verify, then checkpoint ----
$c = Invoke-Command -VMName $VMName -Credential $DomainCred -ArgumentList (, $Shares) -ScriptBlock {
    param($Shares)
    $ok = foreach ($share in $Shares) {
        $acl = Get-Acl "C:\Shares\$share"
        $smb = Get-SmbShare -Name $share -ErrorAction SilentlyContinue
        [pscustomobject]@{
            Share     = [bool]$smb
            ABE       = "$($smb.FolderEnumerationMode)" -eq 'AccessBased'
            NoInherit = $acl.AreAccessRulesProtected
            RW        = [bool]($acl.Access | Where-Object { $_.IdentityReference -eq "HUSKARLS\DL_${share}_RW" -and $_.FileSystemRights -match 'Modify' })
            NoUsers   = -not ($acl.Access | Where-Object { $_.IdentityReference -match 'BUILTIN\\Users|Everyone' })
        }
    }
    [pscustomobject]@{
        Domain    = (Get-CimInstance Win32_ComputerSystem).Domain
        Roles     = @(Get-WindowsFeature FS-FileServer, FS-Resource-Manager | Where-Object Installed).Count -eq 2
        Shares    = @($ok | Where-Object Share).Count
        ABE       = @($ok | Where-Object ABE).Count
        NoInherit = @($ok | Where-Object NoInherit).Count
        RW        = @($ok | Where-Object RW).Count
        NoUsers   = @($ok | Where-Object NoUsers).Count
        CoachDeny = [bool]((Get-Acl 'C:\Shares\Medical').Access | Where-Object { $_.IdentityReference -eq 'HUSKARLS\GG_Coaching' -and $_.AccessControlType -eq 'Deny' })
    }
}
$d = Invoke-Command -VMName 'DC01' -Credential $DomainCred -ArgumentList $IP -ScriptBlock {
    param($IP)
    # Ask the DNS server directly (no cache) and give the new record up to a minute to appear
    $deadline = (Get-Date).AddSeconds(60)
    do {
        $dns = (Resolve-DnsName 'FS01.ad.huskarls.football' -Server 192.168.100.10 -DnsOnly -ErrorAction SilentlyContinue).IPAddress -contains $IP
        if (-not $dns) { Start-Sleep -Seconds 5 }
    } until ($dns -or (Get-Date) -gt $deadline)
    [pscustomobject]@{
        InOU = (Get-ADComputer 'FS01').DistinguishedName -like '*OU=Servers,OU=Huskarls*'
        Dns  = $dns
    }
}

$checks = [ordered]@{
    'FS01 joined to ad.huskarls.football'     = $c.Domain -eq $DomainName
    'FS01 computer account in Servers OU'     = $d.InOU
    'FS01 registered in DNS'                  = $d.Dns
    'File Server and FSRM roles installed'    = $c.Roles
    '5 shares exist'                          = $c.Shares -eq 5
    'Access based enumeration on all 5'       = $c.ABE -eq 5
    'Inheritance removed on all 5'            = $c.NoInherit -eq 5
    'DL RW group has Modify on all 5'         = $c.RW -eq 5
    'No Users or Everyone entries in NTFS'    = $c.NoUsers -eq 5
    'Coaching explicitly denied on Medical'   = $c.CoachDeny
}
$checks.GetEnumerator() | ForEach-Object {
    $r = if ($_.Value) { 'PASS' } else { 'FAIL' }
    Write-Host ("{0,-4}  {1}" -f $r, $_.Key) -ForegroundColor $(if ($_.Value) { 'Green' } else { 'Red' })
}

if ($checks.Values -notcontains $false) {
    if (-not (Get-VMSnapshot -VMName $VMName -Name '07 File server' -ErrorAction SilentlyContinue)) {
        Checkpoint-VM -Name $VMName -SnapshotName '07 File server'
    }
    Write-Host "ALL PASS. Checkpoint '07 File server' taken on FS01." -ForegroundColor Green
}
