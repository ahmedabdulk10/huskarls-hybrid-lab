#Requires -RunAsAdministrator
<#
  08-New-LabGPOs.ps1
  Three GPOs: a firewall policy for workstations, a firewall policy for servers
  (both with logging), and Drive Maps with item level targeting.
  Safe to run twice.
#>

# ---- Section 1: Settings ----
$ErrorActionPreference = 'Stop'
$LocalCred  = Import-Clixml 'C:\Lab\secrets\LabAdmin.xml'
$DomainCred = [pscredential]::new('HUSKARLS\Administrator', $LocalCred.Password)

Invoke-Command -VMName 'DC01' -Credential $DomainCred -ScriptBlock {
    $ErrorActionPreference = 'Stop'
    $domain = Get-ADDomain
    $dns    = $domain.DNSRoot
    $root   = "OU=Huskarls,$($domain.DistinguishedName)"
    $subnet = '192.168.100.0/24'

    # ---- Section 2: Helper that creates a GPO and links it to an OU ----
    function New-LabGpo ($Name, $TargetOU) {
        if (-not (Get-GPO -Name $Name -ErrorAction SilentlyContinue)) { New-GPO -Name $Name | Out-Null }
        if ((Get-GPInheritance -Target $TargetOU).GpoLinks.DisplayName -notcontains $Name) {
            New-GPLink -Name $Name -Target $TargetOU | Out-Null
        }
    }

    # ---- Section 3: Helper that writes firewall settings into a GPO ----
    function Set-LabFirewall ($GpoName, $Rules) {
        $store = "$dns\$GpoName"
        # Firewall on for every profile, block inbound by default, allow outbound, log both allowed and blocked
        Set-NetFirewallProfile -PolicyStore $store -All -Enabled True `
            -DefaultInboundAction Block -DefaultOutboundAction Allow `
            -LogAllowed True -LogBlocked True -LogMaxSizeKilobytes 16384 `
            -LogFileName '%systemroot%\system32\LogFiles\Firewall\pfirewall.log'
        # Clear our old rules, then add the current list (this is what makes a second run safe)
        Get-NetFirewallRule -PolicyStore $store -ErrorAction SilentlyContinue | Remove-NetFirewallRule
        foreach ($rule in $Rules) {
            New-NetFirewallRule -PolicyStore $store -Direction Inbound -Action Allow -Profile Domain -RemoteAddress $subnet @rule | Out-Null
        }
    }

    # ---- Section 4: Workstation firewall GPO (linked to the Workstations OU) ----
    New-LabGpo 'NH Workstation Firewall' "OU=Workstations,$root"
    Set-LabFirewall 'NH Workstation Firewall' @(
        @{ DisplayName = 'NH Allow ping from lab';  Protocol = 'ICMPv4'; IcmpType = 8 }
        @{ DisplayName = 'NH Allow RDP from lab';   Protocol = 'TCP';    LocalPort = 3389 }
    )

    # ---- Section 5: Server firewall GPO (linked to the Servers OU) ----
    New-LabGpo 'NH Server Firewall' "OU=Servers,$root"
    Set-LabFirewall 'NH Server Firewall' @(
        @{ DisplayName = 'NH Allow ping from lab';  Protocol = 'ICMPv4'; IcmpType = 8 }
        @{ DisplayName = 'NH Allow SMB from lab';   Protocol = 'TCP';    LocalPort = 445 }
        @{ DisplayName = 'NH Allow RDP from lab';   Protocol = 'TCP';    LocalPort = 3389 }
        @{ DisplayName = 'NH Allow WinRM from lab'; Protocol = 'TCP';    LocalPort = 5985 }
    )

    # ---- Section 6: Drive Maps GPO (linked to the Users OU) ----
    New-LabGpo 'NH Drive Maps' "OU=Users,$root"
    $Drives = @(
        @{ Letter = 'F'; Share = 'FootballOps'; Label = 'Football Ops'; Group = 'GG_FootballOps' }
        @{ Letter = 'M'; Share = 'Medical';     Label = 'Medical';      Group = 'GG_Medical' }
        @{ Letter = 'S'; Share = 'Scouting';    Label = 'Scouting';     Group = 'GG_Scouting' }
        @{ Letter = 'K'; Share = 'Coaching';    Label = 'Coaching';     Group = 'GG_Coaching' }
        @{ Letter = 'T'; Share = 'TeamShared';  Label = 'Team Shared';  Group = $null }          # no group: everyone gets T:
    )

    # Drive Maps are a Group Policy Preference. There is no cmdlet for them, so we write the same
    # Drives.xml file the GUI editor would write. One <Drive> block per drive letter.
    $now = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $driveXml = foreach ($d in $Drives) {
        # Item level targeting: only map this drive if the user is in the group
        $filter = ''
        if ($d.Group) {
            $sid    = (Get-ADGroup $d.Group).SID.Value
            $filter = "<Filters><FilterGroup bool=`"AND`" not=`"0`" name=`"HUSKARLS\$($d.Group)`" sid=`"$sid`" userContext=`"1`" primaryGroup=`"0`" localGroup=`"0`"/></Filters>"
        }
        # action R = Replace. removePolicy 1 = remove the drive when the user no longer qualifies.
        @"
  <Drive clsid="{935D1B74-9CB8-4e3c-9914-7DD559B7A417}" name="$($d.Letter):" status="$($d.Letter):" image="2" changed="$now" uid="{$([guid]::NewGuid().ToString().ToUpper())}" removePolicy="1" bypassErrors="1">
    <Properties action="R" thisDrive="NOCHANGE" allDrives="NOCHANGE" userName="" path="\\FS01\$($d.Share)" label="$($d.Label)" persistent="0" useLetter="1" letter="$($d.Letter)"/>
    $filter
  </Drive>
"@
    }
    $xml = "<?xml version=`"1.0`" encoding=`"utf-8`"?>`r`n<Drives clsid=`"{8FDDCC1A-0C3C-43cd-A6B4-71A6DF20DA8C}`">`r`n$($driveXml -join "`r`n")`r`n</Drives>"

    # Save it in the GPO's folder in SYSVOL
    $gpo       = Get-GPO -Name 'NH Drive Maps'
    $gpoFolder = "C:\Windows\SYSVOL\sysvol\$dns\Policies\{$($gpo.Id)}"
    New-Item -ItemType Directory -Path "$gpoFolder\User\Preferences\Drives" -Force | Out-Null
    Set-Content -Path "$gpoFolder\User\Preferences\Drives\Drives.xml" -Value $xml -Encoding UTF8

    # Tell clients this GPO now contains Drive Maps, and raise its version so they download it
    $gpoDN   = "CN={$($gpo.Id)},CN=Policies,CN=System,$($domain.DistinguishedName)"
    $version = (Get-ADObject $gpoDN -Properties versionNumber).versionNumber + 65536     # +65536 = user half of the version goes up by 1
    Set-ADObject $gpoDN -Replace @{
        versionNumber          = $version
        gPCUserExtensionNames  = '[{00000000-0000-0000-0000-000000000000}{2EA1A81B-48E5-45E9-8BB7-A6E3AC170006}][{5794DAFD-BE60-433F-88A2-1A31939AC01F}{2EA1A81B-48E5-45E9-8BB7-A6E3AC170006}]'
    }
    (Get-Content "$gpoFolder\GPT.INI") -replace '^Version=.*', "Version=$version" | Set-Content "$gpoFolder\GPT.INI"

    repadmin /syncall /AdeP | Out-Null
}
Write-Host 'GPOs created and linked' -ForegroundColor Green

# ---- Section 7: Verify ----
$g = Invoke-Command -VMName 'DC01' -Credential $DomainCred -ScriptBlock {
    $domain = Get-ADDomain
    $dns    = $domain.DNSRoot
    $root   = "OU=Huskarls,$($domain.DistinguishedName)"
    $report = Get-GPOReport -Name 'NH Drive Maps' -ReportType Xml
    [pscustomobject]@{
        WsLinked   = (Get-GPInheritance -Target "OU=Workstations,$root").GpoLinks.DisplayName -contains 'NH Workstation Firewall'
        SrvLinked  = (Get-GPInheritance -Target "OU=Servers,$root").GpoLinks.DisplayName -contains 'NH Server Firewall'
        MapLinked  = (Get-GPInheritance -Target "OU=Users,$root").GpoLinks.DisplayName -contains 'NH Drive Maps'
        WsRules    = @(Get-NetFirewallRule -PolicyStore "$dns\NH Workstation Firewall").Count
        SrvRules   = @(Get-NetFirewallRule -PolicyStore "$dns\NH Server Firewall").Count
        Logging    = (Get-NetFirewallProfile -PolicyStore "$dns\NH Server Firewall" -Name Domain).LogBlocked -eq 'True'
        MapDrives  = @('FootballOps', 'Medical', 'Scouting', 'Coaching', 'TeamShared' | Where-Object { $report -match "\\\\FS01\\$_" }).Count
        MapTargets = @('GG_FootballOps', 'GG_Medical', 'GG_Scouting', 'GG_Coaching' | Where-Object { $report -match $_ }).Count
    }
}

# FS01 is in the Servers OU, so the server firewall GPO should reach it. Give replication up to 3 minutes.
Write-Host 'Waiting for FS01 to apply the server firewall GPO...'
$deadline = (Get-Date).AddMinutes(3)
do {
    $applied = Invoke-Command -VMName 'FS01' -Credential $DomainCred -ScriptBlock {
        gpupdate /target:computer /force | Out-Null
        @(Get-NetFirewallRule -PolicyStore ActiveStore -ErrorAction SilentlyContinue |
            Where-Object { $_.PolicyStoreSourceType -eq 'GroupPolicy' -and $_.DisplayName -like 'NH *' }).Count
    }
    if ($applied -lt 4) { Start-Sleep -Seconds 15 }
} until ($applied -ge 4 -or (Get-Date) -gt $deadline)

$n = Invoke-Command -VMName 'DC01' -Credential $DomainCred -ScriptBlock {
    $ProgressPreference = 'SilentlyContinue'
    [pscustomobject]@{
        Ping = Test-Connection -ComputerName 'FS01' -Count 2 -Quiet
        Smb  = (Test-NetConnection -ComputerName 'FS01' -Port 445 -WarningAction SilentlyContinue).TcpTestSucceeded
    }
}

$checks = [ordered]@{
    'Workstation firewall GPO linked to Workstations OU' = $g.WsLinked
    'Server firewall GPO linked to Servers OU'           = $g.SrvLinked
    'Drive Maps GPO linked to Users OU'                  = $g.MapLinked
    'Workstation GPO has 2 inbound rules'                = $g.WsRules -eq 2
    'Server GPO has 4 inbound rules'                     = $g.SrvRules -eq 4
    'Firewall logging on in the GPO'                     = $g.Logging
    'Drive Maps GPO has all 5 drives'                    = $g.MapDrives -eq 5
    'Drive Maps targets 4 department groups'             = $g.MapTargets -eq 4
    'FS01 applied the 4 server rules from the GPO'       = $applied -ge 4
    'DC01 can ping FS01'                                 = $n.Ping
    'DC01 can reach FS01 on SMB (TCP 445)'               = $n.Smb
}
$checks.GetEnumerator() | ForEach-Object {
    $r = if ($_.Value) { 'PASS' } else { 'FAIL' }
    Write-Host ("{0,-4}  {1}" -f $r, $_.Key) -ForegroundColor $(if ($_.Value) { 'Green' } else { 'Red' })
}

if ($checks.Values -notcontains $false) {
    foreach ($vm in 'DC01', 'DC02', 'FS01') {
        if (-not (Get-VMSnapshot -VMName $vm -Name '08 GPOs' -ErrorAction SilentlyContinue)) {
            Checkpoint-VM -Name $vm -SnapshotName '08 GPOs'
        }
    }
    Write-Host "ALL PASS. Checkpoint '08 GPOs' taken on DC01, DC02 and FS01." -ForegroundColor Green
}
