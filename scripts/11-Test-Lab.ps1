#Requires -RunAsAdministrator
<#
  11-Test-Lab.ps1
  Health check for the whole lab. Reads and reports only, changes nothing.
  Areas: VMs, replication, DNS, DHCP, shares, GPO application, drive maps, recovery.
#>

# ---- Section 1: Settings ----
$Domain     = 'ad.huskarls.football'
$Password   = (Import-Clixml 'C:\Lab\secrets\LabAdmin.xml').Password
$DomainCred = [pscredential]::new('HUSKARLS\Administrator', $Password)
$CoachCred  = [pscredential]::new('HUSKARLS\lortega', $Password)
$DoctorCred = [pscredential]::new('HUSKARLS\rstein', $Password)
$Results    = @()

function Add-Result ($Area, $Check, $Pass) {
    $script:Results += [pscustomobject]@{ Area = $Area; Check = $Check; Result = if ($Pass) { 'PASS' } else { 'FAIL' } }
}

# ---- Section 2: VMs ----
foreach ($vm in 'DC01', 'DC02', 'FS01', 'CL01') {
    Add-Result 'VMs' "$vm is running" ((Get-VM $vm).State -eq 'Running')
}
if ($Results.Result -contains 'FAIL') { $Results | Format-Table -AutoSize; Write-Host 'Start the stopped VMs, then run this again.' -ForegroundColor Red; return }

# ---- Section 3: Collect facts from DC01 (AD, replication, DNS, DHCP, GPOs, recovery) ----
$dc = Invoke-Command -VMName 'DC01' -Credential $DomainCred -ArgumentList $Domain -ScriptBlock {
    param($Domain)
    $root    = "OU=Huskarls,$((Get-ADDomain).DistinguishedName)"
    $dcs     = Get-ADDomainController -Filter *
    $repl    = repadmin /showrepl * /csv | ConvertFrom-Csv
    $servers = '192.168.100.10', '192.168.100.11'
    $records = @{ 'DC01' = '192.168.100.10'; 'DC02' = '192.168.100.11'; 'FS01' = '192.168.100.20'; 'CL01' = '192.168.100.50' }

    # Ask each DNS server directly for each record and for the DC locator SRV records
    $goodA = 0; $goodSrv = 0
    foreach ($s in $servers) {
        foreach ($name in $records.Keys) {
            if ((Resolve-DnsName "$name.$Domain" -Server $s -DnsOnly -ErrorAction SilentlyContinue).IPAddress -contains $records[$name]) { $goodA++ }
        }
        $srv = Resolve-DnsName "_ldap._tcp.dc._msdcs.$Domain" -Type SRV -Server $s -DnsOnly -ErrorAction SilentlyContinue | Where-Object Type -eq 'SRV'
        if (@($srv).Count -eq 2) { $goodSrv++ }
    }

    $scope  = Get-DhcpServerv4Scope -ScopeId 192.168.100.0 -ErrorAction SilentlyContinue
    $lease  = Get-DhcpServerv4Lease -IPAddress 192.168.100.50 -ErrorAction SilentlyContinue
    $report = Get-GPOReport -Name 'NH Drive Maps' -ReportType Xml

    [pscustomobject]@{
        DCCount      = @($dcs).Count
        AllGC        = @($dcs | Where-Object IsGlobalCatalog).Count -eq 2
        ReplLinks    = @($repl).Count
        ReplFailures = @($repl | Where-Object 'Number of Failures' -ne '0').Count
        Users        = @(Get-ADUser -Filter * -SearchBase "OU=Users,$root").Count
        UsersOnDC02  = @(Get-ADUser -Filter * -SearchBase "OU=Users,$root" -Server 'DC02').Count
        GoodA        = $goodA
        GoodSrv      = $goodSrv
        ReverseZone  = [bool](Get-DnsServerZone -Name '100.168.192.in-addr.arpa' -ErrorAction SilentlyContinue)
        Internet     = [bool](Resolve-DnsName 'microsoft.com' -ErrorAction SilentlyContinue)
        DhcpService  = (Get-Service DHCPServer).Status -eq 'Running'
        DhcpAuth     = [bool](Get-DhcpServerInDC | Where-Object IPAddress -eq '192.168.100.10')
        DhcpScope    = $scope.State -eq 'Active'
        DhcpLease    = "$($lease.HostName)" -like 'CL01*' -and "$($lease.AddressState)" -like 'Active*'
        WsLinked     = (Get-GPInheritance -Target "OU=Workstations,$root").GpoLinks.DisplayName -contains 'NH Workstation Firewall'
        SrvLinked    = (Get-GPInheritance -Target "OU=Servers,$root").GpoLinks.DisplayName -contains 'NH Server Firewall'
        MapLinked    = (Get-GPInheritance -Target "OU=Users,$root").GpoLinks.DisplayName -contains 'NH Drive Maps'
        MapDrives    = @('FootballOps', 'Medical', 'Scouting', 'Coaching', 'TeamShared' | Where-Object { $report -match "\\\\FS01\\$_" }).Count
        RecycleBin   = [bool](Get-ADOptionalFeature 'Recycle Bin Feature').EnabledScopes
        Backups      = @(Get-WBBackupSet -ErrorAction SilentlyContinue).Count
    }
}

# ---- Section 4: Collect facts from DC02, FS01 and CL01 ----
$dc2 = Invoke-Command -VMName 'DC02' -Credential $DomainCred -ScriptBlock {
    [pscustomobject]@{
        Services = @(Get-Service NTDS, DNS, Netlogon, ADWS, KDC | Where-Object Status -ne 'Running').Count -eq 0
        Sysvol   = [bool](Get-SmbShare SYSVOL -ErrorAction SilentlyContinue)
    }
}
$fs = Invoke-Command -VMName 'FS01' -Credential $DomainCred -ScriptBlock {
    $shares = Get-SmbShare | Where-Object Name -in 'FootballOps', 'Medical', 'Scouting', 'Coaching', 'TeamShared'
    $fw     = Get-NetFirewallProfile -PolicyStore ActiveStore
    [pscustomobject]@{
        Shares   = @($shares).Count
        ABE      = @($shares | Where-Object { "$($_.FolderEnumerationMode)" -eq 'AccessBased' }).Count
        GpoRules = @(Get-NetFirewallRule -PolicyStore ActiveStore | Where-Object { $_.PolicyStoreSourceType -eq 'GroupPolicy' -and $_.DisplayName -like 'NH *' }).Count
        FwOn     = @($fw | Where-Object { "$($_.Enabled)" -eq 'True' }).Count -eq 3
        FwLog    = @($fw | Where-Object { "$($_.LogBlocked)" -eq 'True' }).Count -eq 3
    }
}
$cl = Invoke-Command -VMName 'CL01' -Credential $DomainCred -ArgumentList $CoachCred, $DoctorCred -ScriptBlock {
    param($CoachCred, $DoctorCred)
    function Test-Share ($Root, $Cred) {
        $canRead = $false
        try {
            New-PSDrive -Name 'LabTest' -PSProvider FileSystem -Root $Root -Credential $Cred -ErrorAction Stop | Out-Null
            $null = Get-Content 'LabTest:\Welcome.txt' -ErrorAction Stop
            $canRead = $true
        } catch { }
        finally { Remove-PSDrive -Name 'LabTest' -ErrorAction SilentlyContinue }
        $canRead
    }
    $fw = Get-NetFirewallProfile -PolicyStore ActiveStore
    [pscustomobject]@{
        IP            = (Get-NetIPAddress -AddressFamily IPv4 | Where-Object IPAddress -like '192.168.100.*').IPAddress
        GpoRules      = @(Get-NetFirewallRule -PolicyStore ActiveStore | Where-Object { $_.PolicyStoreSourceType -eq 'GroupPolicy' -and $_.DisplayName -like 'NH *' }).Count
        FwOn          = @($fw | Where-Object { "$($_.Enabled)" -eq 'True' }).Count -eq 3
        CoachCoaching = Test-Share '\\FS01\Coaching'   $CoachCred
        CoachTeam     = Test-Share '\\FS01\TeamShared' $CoachCred
        CoachMedical  = Test-Share '\\FS01\Medical'    $CoachCred
        DoctorMedical = Test-Share '\\FS01.ad.huskarls.football\Medical' $DoctorCred
        # Which GPOs applied to the coach at his last sign in (needs lortega to have signed in once)
        CoachPolicy   = (gpresult /user HUSKARLS\lortega /scope user /r 2>&1 | Out-String) -match 'NH Drive Maps'
    }
}

# ---- Section 5: Turn the facts into pass or fail ----
Add-Result 'Replication' 'Domain has 2 DCs, both global catalogs'         ($dc.DCCount -eq 2 -and $dc.AllGC)
Add-Result 'Replication' 'Replication links exist with 0 failures'        ($dc.ReplLinks -gt 0 -and $dc.ReplFailures -eq 0)
Add-Result 'Replication' "Same user count on DC01 and DC02 ($($dc.Users))" ($dc.Users -gt 0 -and $dc.Users -eq $dc.UsersOnDC02)
Add-Result 'Replication' 'DC02 services up and SYSVOL shared'             ($dc2.Services -and $dc2.Sysvol)

Add-Result 'DNS' 'Both DNS servers answer all 4 host records'             ($dc.GoodA -eq 8)
Add-Result 'DNS' 'Both DNS servers list both DCs in the SRV records'      ($dc.GoodSrv -eq 2)
Add-Result 'DNS' 'Reverse lookup zone exists'                             $dc.ReverseZone
Add-Result 'DNS' 'Forwarders resolve internet names'                      $dc.Internet

Add-Result 'DHCP' 'Service running and authorized in AD'                  ($dc.DhcpService -and $dc.DhcpAuth)
Add-Result 'DHCP' 'Scope is active'                                       $dc.DhcpScope
Add-Result 'DHCP' 'CL01 holds its reserved lease (192.168.100.50)'        ($dc.DhcpLease -and $cl.IP -eq '192.168.100.50')

Add-Result 'Shares' '5 shares with access based enumeration'              ($fs.Shares -eq 5 -and $fs.ABE -eq 5)
Add-Result 'Shares' 'Coach can open Coaching and Team Shared'             ($cl.CoachCoaching -and $cl.CoachTeam)
Add-Result 'Shares' 'Coach is BLOCKED from Medical'                       (-not $cl.CoachMedical)
Add-Result 'Shares' 'Doctor can open Medical'                             $cl.DoctorMedical

Add-Result 'GPO' 'All 3 GPOs linked to their OUs'                         ($dc.WsLinked -and $dc.SrvLinked -and $dc.MapLinked)
Add-Result 'GPO' 'FS01 applied 4 server firewall rules'                   ($fs.GpoRules -eq 4)
Add-Result 'GPO' 'CL01 applied 2 workstation firewall rules'              ($cl.GpoRules -eq 2)
Add-Result 'GPO' 'Firewall on for all profiles (FS01 and CL01)'           ($fs.FwOn -and $cl.FwOn)
Add-Result 'GPO' 'Firewall logging on (FS01)'                             $fs.FwLog

Add-Result 'Drive maps' 'Drive Maps GPO holds all 5 drives'               ($dc.MapDrives -eq 5)
Add-Result 'Drive maps' 'Drive Maps GPO applied to the coach on CL01'     $cl.CoachPolicy

Add-Result 'Recovery' 'AD Recycle Bin enabled'                            $dc.RecycleBin
Add-Result 'Recovery' 'DC01 system state backup exists'                   ($dc.Backups -ge 1)

# ---- Section 6: Report ----
$Results | Format-Table -AutoSize
$fails = @($Results | Where-Object Result -eq 'FAIL').Count
if ($fails -eq 0) { Write-Host "ALL PASS ($($Results.Count) checks)" -ForegroundColor Green }
else              { Write-Host "$fails of $($Results.Count) checks failed" -ForegroundColor Red }
