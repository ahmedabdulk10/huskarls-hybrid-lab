#Requires -RunAsAdministrator
<#
  10-Join-LabClient.ps1
  CL01: join the domain into the Workstations OU, apply the workstation firewall GPO,
  then prove share access from the client as a coach and as a doctor.
  Safe to run twice.
#>

# ---- Section 1: Settings ----
$ErrorActionPreference = 'Stop'
$VMName        = 'CL01'
$DomainName    = 'ad.huskarls.football'
$WorkstationOU = 'OU=Workstations,OU=Huskarls,DC=ad,DC=huskarls,DC=football'

$Password   = (Import-Clixml 'C:\Lab\secrets\LabAdmin.xml').Password
$LocalCred  = [pscredential]::new('CL01\labadmin', $Password)
$DomainCred = [pscredential]::new('HUSKARLS\Administrator', $Password)
$CoachCred  = [pscredential]::new('HUSKARLS\lortega', $Password)   # Luis Ortega, Offensive Coordinator
$DoctorCred = [pscredential]::new('HUSKARLS\rstein', $Password)    # Rachel Stein, Head Team Physician

if ((Get-VM $VMName).State -ne 'Running') { Start-VM $VMName; Wait-VM $VMName -For Heartbeat }

$Cred = $LocalCred
try { Invoke-Command -VMName $VMName -Credential $DomainCred -ScriptBlock { $true } | Out-Null; $Cred = $DomainCred } catch { }

# ---- Section 2: Join the domain, straight into the Workstations OU ----
$joined = Invoke-Command -VMName $VMName -Credential $Cred -ScriptBlock { (Get-CimInstance Win32_ComputerSystem).PartOfDomain }
if (-not $joined) {
    Invoke-Command -VMName $VMName -Credential $LocalCred -ArgumentList $DomainName, $DomainCred, $WorkstationOU -ScriptBlock {
        param($DomainName, $DomainCred, $WorkstationOU)
        Add-Computer -DomainName $DomainName -Credential $DomainCred -OUPath $WorkstationOU -WarningAction SilentlyContinue
    }
    Restart-VM -Name $VMName -Force -Wait -For Heartbeat
    Write-Host "$VMName joined $DomainName" -ForegroundColor Green
} else {
    Write-Host "$VMName is already domain joined, skipping" -ForegroundColor Yellow
}

# Wait until a domain account can sign in to CL01
$deadline = (Get-Date).AddMinutes(10)
do {
    Start-Sleep -Seconds 10
    $up = try { Invoke-Command -VMName $VMName -Credential $DomainCred -ScriptBlock { $true } } catch { $false }
} until ($up -or (Get-Date) -gt $deadline)
if (-not $up) { throw 'Could not sign in to CL01 with the domain account.' }

# ---- Section 3: Let domain users sign in through the Hyper-V console window ----
# Hyper-V's enhanced session uses Remote Desktop under the hood, so users need this group. Lab convenience only.
Invoke-Command -VMName $VMName -Credential $DomainCred -ScriptBlock {
    try { Add-LocalGroupMember -Group 'Remote Desktop Users' -Member 'HUSKARLS\Domain Users' -ErrorAction Stop } catch { }
}

# ---- Section 4: Apply Group Policy and wait for the workstation firewall rules ----
Write-Host 'Waiting for CL01 to apply the workstation firewall GPO...'
$deadline = (Get-Date).AddMinutes(3)
do {
    $applied = Invoke-Command -VMName $VMName -Credential $DomainCred -ScriptBlock {
        gpupdate /target:computer /force | Out-Null
        @(Get-NetFirewallRule -PolicyStore ActiveStore -ErrorAction SilentlyContinue |
            Where-Object { $_.PolicyStoreSourceType -eq 'GroupPolicy' -and $_.DisplayName -like 'NH *' }).Count
    }
    if ($applied -lt 2) { Start-Sleep -Seconds 15 }
} until ($applied -ge 2 -or (Get-Date) -gt $deadline)

# ---- Section 5: Verify ----
$c = Invoke-Command -VMName $VMName -Credential $DomainCred -ArgumentList $CoachCred, $DoctorCred -ScriptBlock {
    param($CoachCred, $DoctorCred)

    # Connect to a share as a given user and try to read the sample file
    function Test-Share ($Root, $Cred) {
        # "Access is denied" is an expected answer here, so it becomes $false instead of stopping the script
        $canRead = $false
        try {
            New-PSDrive -Name 'LabTest' -PSProvider FileSystem -Root $Root -Credential $Cred -ErrorAction Stop | Out-Null
            $null = Get-Content 'LabTest:\Welcome.txt' -ErrorAction Stop    # a real read of the file
            $canRead = $true
        } catch { }
        finally { Remove-PSDrive -Name 'LabTest' -ErrorAction SilentlyContinue }
        $canRead    # exactly one answer: true or false
    }

    # Windows allows only one user per server name at a time, so the coach uses the short name
    # and the doctor uses the full name. Both point at the same server.
    [pscustomobject]@{
        Domain        = (Get-CimInstance Win32_ComputerSystem).Domain
        IP            = (Get-NetIPAddress -AddressFamily IPv4 | Where-Object IPAddress -like '192.168.100.*').IPAddress
        DnsServers    = @((Get-DnsClientServerAddress -AddressFamily IPv4).ServerAddresses | Select-Object -Unique).Count
        CoachCoaching = Test-Share '\\FS01\Coaching'   $CoachCred
        CoachTeam     = Test-Share '\\FS01\TeamShared' $CoachCred
        CoachMedical  = Test-Share '\\FS01\Medical'    $CoachCred
        DoctorMedical = Test-Share '\\FS01.ad.huskarls.football\Medical' $DoctorCred
    }
}
$d = Invoke-Command -VMName 'DC01' -Credential $DomainCred -ScriptBlock {
    [pscustomobject]@{
        InOU = (Get-ADComputer 'CL01').DistinguishedName -like '*OU=Workstations,OU=Huskarls*'
        Ping = Test-Connection -ComputerName 'CL01' -Count 2 -Quiet
    }
}

$checks = [ordered]@{
    'CL01 joined to ad.huskarls.football'           = $c.Domain -eq $DomainName
    'CL01 computer account in Workstations OU'      = $d.InOU
    'CL01 has its reserved IP 192.168.100.50'       = $c.IP -eq '192.168.100.50'
    'CL01 uses both DCs for DNS'                    = $c.DnsServers -eq 2
    'CL01 applied the 2 workstation firewall rules' = $applied -ge 2
    'DC01 can ping CL01 (allowed by the GPO rule)'  = $d.Ping
    'Coach can open the Coaching share'             = $c.CoachCoaching
    'Coach can open the Team Shared share'          = $c.CoachTeam
    'Coach is BLOCKED from the Medical share'       = -not $c.CoachMedical
    'Doctor can open the Medical share'             = $c.DoctorMedical
}
$checks.GetEnumerator() | ForEach-Object {
    $r = if ($_.Value) { 'PASS' } else { 'FAIL' }
    Write-Host ("{0,-4}  {1}" -f $r, $_.Key) -ForegroundColor $(if ($_.Value) { 'Green' } else { 'Red' })
}

if ($checks.Values -notcontains $false) {
    if (-not (Get-VMSnapshot -VMName $VMName -Name '10 Domain joined' -ErrorAction SilentlyContinue)) {
        Checkpoint-VM -Name $VMName -SnapshotName '10 Domain joined'
    }
    Write-Host "ALL PASS. Checkpoint '10 Domain joined' taken on CL01." -ForegroundColor Green
}
