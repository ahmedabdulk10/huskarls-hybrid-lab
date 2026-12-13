#Requires -RunAsAdministrator
<#
  04-New-LabDC02.ps1
  DC02: static IP, AD DS role, promoted as a second DC (global catalog + DNS)
  in ad.huskarls.football. Then both DCs point DNS at each other and replication is checked.
  Safe to run twice.
#>

# ---- Section 1: Settings ----
$ErrorActionPreference = 'Stop'
$VMName     = 'DC02'
$IP         = '192.168.100.11'
$DC01IP     = '192.168.100.10'
$Prefix     = 24
$Gateway    = '192.168.100.1'
$DomainName = 'ad.huskarls.football'
$NetBIOS    = 'HUSKARLS'

$LocalCred  = Import-Clixml 'C:\Lab\secrets\LabAdmin.xml'
$DomainCred = [pscredential]::new("$NetBIOS\Administrator", $LocalCred.Password)

$Cred = $LocalCred
try { Invoke-Command -VMName $VMName -Credential $DomainCred -ScriptBlock { $true } | Out-Null; $Cred = $DomainCred } catch { }

# ---- Section 2: Static IP, DNS pointing at DC01 (so DC02 can find the domain) ----
Invoke-Command -VMName $VMName -Credential $Cred -ArgumentList $IP, $Prefix, $Gateway, $DC01IP -ScriptBlock {
    param($IP, $Prefix, $Gateway, $DC01IP)
    $nic = Get-NetAdapter | Where-Object Status -eq 'Up' | Select-Object -First 1
    if ((Get-NetIPAddress -InterfaceIndex $nic.ifIndex -AddressFamily IPv4).IPAddress -ne $IP) {
        Set-NetIPInterface -InterfaceIndex $nic.ifIndex -Dhcp Disabled
        Get-NetIPAddress -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 | Remove-NetIPAddress -Confirm:$false
        New-NetIPAddress -InterfaceIndex $nic.ifIndex -IPAddress $IP -PrefixLength $Prefix -DefaultGateway $Gateway | Out-Null
    }
    Set-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -ServerAddresses $DC01IP
}
Write-Host "Static IP $IP set on $VMName, DNS pointing at DC01" -ForegroundColor Green

# ---- Section 3: Install AD DS and promote as an additional DC ----
$isDC = Invoke-Command -VMName $VMName -Credential $Cred -ScriptBlock { (Get-CimInstance Win32_ComputerSystem).DomainRole -ge 4 }
if (-not $isDC) {
    Write-Host 'Installing AD DS and promoting DC02. Takes about 5 to 10 minutes...' -ForegroundColor Cyan
    Invoke-Command -VMName $VMName -Credential $LocalCred -ArgumentList $DomainName, $DomainCred, $LocalCred.Password -ScriptBlock {
        param($DomainName, $DomainCred, $SafeModePassword)
        Install-WindowsFeature -Name AD-Domain-Services -IncludeManagementTools | Out-Null
        Install-ADDSDomainController -DomainName $DomainName -Credential $DomainCred `
            -ReplicationSourceDC "DC01.$DomainName" -InstallDns -SafeModeAdministratorPassword $SafeModePassword `
            -NoRebootOnCompletion -Force -WarningAction SilentlyContinue | Out-Null
    }
    Restart-VM -Name $VMName -Force -Wait -For Heartbeat
} else {
    Write-Host "$VMName is already a domain controller, skipping promotion" -ForegroundColor Yellow
}

# ---- Section 4: Wait for AD and the replicated DNS zones on DC02 ----
Write-Host 'Waiting for AD and DNS zones on DC02...'
$deadline = (Get-Date).AddMinutes(20)
do {
    Start-Sleep -Seconds 20
    $ready = try {
        Invoke-Command -VMName $VMName -Credential $DomainCred -ArgumentList $DomainName -ScriptBlock {
            param($DomainName)
            Set-Service ADWS -StartupType Automatic
            Start-Service ADWS -ErrorAction SilentlyContinue
            $null = Get-ADDomain
            $zones = (Get-DnsServerZone).ZoneName
            if ($zones -notcontains $DomainName -or $zones -notcontains "_msdcs.$DomainName") {
                Restart-Service DNS   # zones arrive by replication; restart DNS so it loads them
                $false
            } else { $true }
        }
    } catch { $false }
} until ($ready -or (Get-Date) -gt $deadline)
if (-not $ready) { throw 'DC02 did not finish coming online. Paste this error and we will check it.' }

# ---- Section 5: Point each DC at its partner first, itself second ----
foreach ($pair in @(@{ VM = 'DC01'; Dns = $IP, $DC01IP }, @{ VM = 'DC02'; Dns = $DC01IP, $IP })) {
    Invoke-Command -VMName $pair.VM -Credential $DomainCred -ArgumentList (, $pair.Dns) -ScriptBlock {
        param($Dns)
        $nic = Get-NetAdapter | Where-Object Status -eq 'Up' | Select-Object -First 1
        Set-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -ServerAddresses $Dns
        Clear-DnsClientCache
        ipconfig /registerdns | Out-Null
    }
}
Invoke-Command -VMName 'DC02' -Credential $DomainCred -ScriptBlock { Restart-Service Netlogon }
Write-Host 'DNS on both DCs: partner first, self second' -ForegroundColor Green

# ---- Section 6: Force replication, then verify ----
$c = Invoke-Command -VMName 'DC01' -Credential $DomainCred -ArgumentList $DomainName -ScriptBlock {
    param($DomainName)
    repadmin /syncall /AdeP | Out-Null
    Start-Sleep -Seconds 15
    $repl = repadmin /showrepl * /csv | ConvertFrom-Csv
    $srv  = Resolve-DnsName "_ldap._tcp.dc._msdcs.$DomainName" -Type SRV -ErrorAction SilentlyContinue
    $dc02 = Get-ADDomainController -Identity DC02
    [pscustomobject]@{
        DCCount      = @(Get-ADDomainController -Filter *).Count
        DC02IsGC     = $dc02.IsGlobalCatalog
        ReplLinks    = @($repl).Count
        ReplFailures = @($repl | Where-Object 'Number of Failures' -ne '0').Count
        DC02InSRV    = [bool]($srv | Where-Object NameTarget -like 'DC02*')
    }
}
$z = Invoke-Command -VMName 'DC02' -Credential $DomainCred -ArgumentList $DomainName -ScriptBlock {
    param($DomainName)
    [pscustomobject]@{
        DnsZones = (Get-DnsServerZone).ZoneName -contains $DomainName
        Services = @(Get-Service NTDS, DNS, Netlogon, ADWS | Where-Object Status -ne 'Running').Count -eq 0
    }
}

$checks = [ordered]@{
    'Domain has 2 DCs'                  = $c.DCCount -eq 2
    'DC02 is a global catalog'          = $c.DC02IsGC
    'DC02 hosts the AD DNS zones'       = $z.DnsZones
    'DC02 SRV record registered'        = $c.DC02InSRV
    'Replication links exist'           = $c.ReplLinks -gt 0
    'Replication has 0 failures'        = $c.ReplFailures -eq 0
    'DC02 NTDS, DNS, Netlogon, ADWS up' = $z.Services
}
$checks.GetEnumerator() | ForEach-Object {
    $r = if ($_.Value) { 'PASS' } else { 'FAIL' }
    Write-Host ("{0,-4}  {1}" -f $r, $_.Key) -ForegroundColor $(if ($_.Value) { 'Green' } else { 'Red' })
}

if ($checks.Values -notcontains $false) {
    foreach ($vm in 'DC01', 'DC02') {
        if (-not (Get-VMSnapshot -VMName $vm -Name '04 Two DCs' -ErrorAction SilentlyContinue)) {
            Checkpoint-VM -Name $vm -SnapshotName '04 Two DCs'
        }
    }
    Write-Host "ALL PASS. Checkpoint '04 Two DCs' taken on DC01 and DC02." -ForegroundColor Green
}
