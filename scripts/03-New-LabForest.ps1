#Requires -RunAsAdministrator
<#
  03-New-LabForest.ps1
  DC01: static IP, AD DS role, new forest ad.huskarls.football with DNS,
  DNS forwarders and a reverse lookup zone. Runs from the host over PowerShell Direct.
  Safe to run twice: skips the promotion if DC01 is already a domain controller.
#>

# ---- Section 1: Settings ----
$ErrorActionPreference = 'Stop'   # any error stops the script instead of carrying on
$VMName     = 'DC01'
$IP         = '192.168.100.10'
$Prefix     = 24
$Gateway    = '192.168.100.1'
$DomainName = 'ad.huskarls.football'
$NetBIOS    = 'HUSKARLS'
$Forwarders = '1.1.1.1', '8.8.8.8'

$LocalCred  = Import-Clixml 'C:\Lab\secrets\LabAdmin.xml'
$DomainCred = [pscredential]::new("$NetBIOS\Administrator", $LocalCred.Password)

# A DC has no local accounts, so once DC01 is promoted we must sign in with the domain account
$Cred = $LocalCred
try { Invoke-Command -VMName $VMName -Credential $DomainCred -ScriptBlock { $true } | Out-Null; $Cred = $DomainCred } catch { }

# ---- Section 2: Static IP, DNS pointing at itself ----
Invoke-Command -VMName $VMName -Credential $Cred -ArgumentList $IP, $Prefix, $Gateway -ScriptBlock {
    param($IP, $Prefix, $Gateway)
    $nic = Get-NetAdapter | Where-Object Status -eq 'Up' | Select-Object -First 1
    $current = (Get-NetIPAddress -InterfaceIndex $nic.ifIndex -AddressFamily IPv4).IPAddress
    if ($current -ne $IP) {
        Set-NetIPInterface -InterfaceIndex $nic.ifIndex -Dhcp Disabled
        Get-NetIPAddress -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 | Remove-NetIPAddress -Confirm:$false
        New-NetIPAddress -InterfaceIndex $nic.ifIndex -IPAddress $IP -PrefixLength $Prefix -DefaultGateway $Gateway | Out-Null
    }
    Set-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -ServerAddresses $IP
}
Write-Host "Static IP $IP set on $VMName" -ForegroundColor Green

# ---- Section 3: Install AD DS and promote the new forest ----
$isDC = Invoke-Command -VMName $VMName -Credential $Cred -ScriptBlock { (Get-CimInstance Win32_ComputerSystem).DomainRole -ge 4 }
if (-not $isDC) {
    Write-Host 'Installing AD DS and creating the forest. Takes about 5 minutes...' -ForegroundColor Cyan
    Invoke-Command -VMName $VMName -Credential $LocalCred -ArgumentList $DomainName, $NetBIOS, $LocalCred.Password -ScriptBlock {
        param($DomainName, $NetBIOS, $SafeModePassword)
        Install-WindowsFeature -Name AD-Domain-Services -IncludeManagementTools | Out-Null
        Install-ADDSForest -DomainName $DomainName -DomainNetbiosName $NetBIOS -InstallDns `
            -SafeModeAdministratorPassword $SafeModePassword -NoRebootOnCompletion -Force -WarningAction SilentlyContinue | Out-Null
    }
    Restart-VM -Name $VMName -Force -Wait -For Heartbeat
} else {
    Write-Host "$VMName is already a domain controller, skipping promotion" -ForegroundColor Yellow
}

# ---- Section 4: Wait for Active Directory to come online ----
Write-Host 'Waiting for AD to come online (first boot as a DC is slow)...'
$deadline = (Get-Date).AddMinutes(20)
do {
    Start-Sleep -Seconds 20
    $domain = try {
        Invoke-Command -VMName $VMName -Credential $DomainCred -ScriptBlock {
            # ADWS can give up if it starts before AD is ready; the AD cmdlets need it
            Set-Service ADWS -StartupType Automatic
            Start-Service ADWS -ErrorAction SilentlyContinue
            (Get-ADDomain).DNSRoot
        }
    } catch { $null }
} until ($domain -or (Get-Date) -gt $deadline)
if (-not $domain) { throw 'AD did not come online. Open DC01 in Hyper-V Manager and check the screen.' }

# ---- Section 5: DNS forwarders and reverse lookup zone ----
Invoke-Command -VMName $VMName -Credential $DomainCred -ArgumentList (, $Forwarders) -ScriptBlock {
    param($Forwarders)
    $domain = (Get-ADDomain).DNSRoot

    # The AD zones must exist: the domain zone and _msdcs (where DCs publish their SRV records)
    if (-not (Get-DnsServerZone -Name $domain -ErrorAction SilentlyContinue)) {
        Restart-Service DNS   # first try: DNS may have started before AD and missed loading them
        Start-Sleep -Seconds 15
    }
    if (-not (Get-DnsServerZone -Name $domain -ErrorAction SilentlyContinue)) {
        Add-DnsServerPrimaryZone -Name $domain -ReplicationScope Domain -DynamicUpdate Secure
    }
    if (-not (Get-DnsServerZone -Name "_msdcs.$domain" -ErrorAction SilentlyContinue)) {
        Add-DnsServerPrimaryZone -Name "_msdcs.$domain" -ReplicationScope Forest -DynamicUpdate Secure
    }

    Set-DnsServerForwarder -IPAddress $Forwarders
    if (-not (Get-DnsServerZone -Name '100.168.192.in-addr.arpa' -ErrorAction SilentlyContinue)) {
        Add-DnsServerPrimaryZone -NetworkId '192.168.100.0/24' -ReplicationScope Forest
    }
    ipconfig /registerdns | Out-Null
    # Netlogon writes the DC locator SRV records; restarting it makes it register them again
    Restart-Service Netlogon
    Clear-DnsClientCache
    Start-Sleep -Seconds 15
}
Write-Host 'DNS forwarders and reverse zone set' -ForegroundColor Green

# ---- Section 6: Verify, then checkpoint ----
$c = Invoke-Command -VMName $VMName -Credential $DomainCred -ScriptBlock {
    $d = Get-ADDomain
    [pscustomobject]@{
        Domain    = $d.DNSRoot
        NetBIOS   = $d.NetBIOSName
        GC        = (Get-ADDomainController).IsGlobalCatalog
        SRV       = [bool](Resolve-DnsName "_ldap._tcp.dc._msdcs.$($d.DNSRoot)" -Type SRV -ErrorAction SilentlyContinue)
        Internet  = [bool](Resolve-DnsName 'microsoft.com' -ErrorAction SilentlyContinue)
        Services  = @(Get-Service NTDS, DNS, Netlogon, ADWS | Where-Object Status -ne 'Running').Count -eq 0
    }
}

$checks = [ordered]@{
    "Domain is $DomainName"        = $c.Domain -eq $DomainName
    "NetBIOS is $NetBIOS"          = $c.NetBIOS -eq $NetBIOS
    'DC01 is a global catalog'     = $c.GC
    'DC SRV records in DNS'        = $c.SRV
    'Resolves internet names'      = $c.Internet
    'NTDS, DNS, Netlogon, ADWS up' = $c.Services
}
$checks.GetEnumerator() | ForEach-Object {
    $r = if ($_.Value) { 'PASS' } else { 'FAIL' }
    Write-Host ("{0,-4}  {1}" -f $r, $_.Key) -ForegroundColor $(if ($_.Value) { 'Green' } else { 'Red' })
}

if ($checks.Values -notcontains $false) {
    if (-not (Get-VMSnapshot -VMName $VMName -Name '03 DC01 promoted' -ErrorAction SilentlyContinue)) {
        Checkpoint-VM -Name $VMName -SnapshotName '03 DC01 promoted'
    }
    Write-Host "ALL PASS. Checkpoint '03 DC01 promoted' taken." -ForegroundColor Green
}
