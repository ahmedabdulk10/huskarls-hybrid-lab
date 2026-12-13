#Requires -RunAsAdministrator
<#
  01-New-LabNetwork.ps1
  Creates the NH-LAB internal switch, gives the host 192.168.100.1 on it,
  and adds NAT so lab VMs can reach the internet through the host.
  Safe to run twice: every step checks first and skips if already done.
#>

# ---- Section 1: Settings ----
$SwitchName = 'NH-LAB'
$HostIP     = '192.168.100.1'
$PrefixLen  = 24
$NatName    = 'NHLabNat'
$NatPrefix  = '192.168.100.0/24'

# ---- Section 2: Check for NAT conflicts ----
# Windows only supports one NetNat object reliably. Stop if a different one exists.
$otherNat = Get-NetNat -ErrorAction SilentlyContinue | Where-Object Name -ne $NatName
if ($otherNat) {
    Write-Warning "Another NetNat already exists: $($otherNat.Name) ($($otherNat.InternalIPInterfaceAddressPrefix))"
    Write-Warning "Remove it with Remove-NetNat -Name '$($otherNat.Name)' if it is from the old lab, then run this again."
    return
}

# ---- Section 3: Create the internal switch ----
if (-not (Get-VMSwitch -Name $SwitchName -ErrorAction SilentlyContinue)) {
    New-VMSwitch -Name $SwitchName -SwitchType Internal | Out-Null
    Write-Host "Created switch $SwitchName" -ForegroundColor Green
} else {
    Write-Host "Switch $SwitchName already exists, skipping" -ForegroundColor Yellow
}

# ---- Section 4: Give the host its gateway IP on the switch ----
$adapter = Get-NetAdapter -Name "vEthernet ($SwitchName)"
$hasIP   = Get-NetIPAddress -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
           Where-Object IPAddress -eq $HostIP
if (-not $hasIP) {
    New-NetIPAddress -InterfaceIndex $adapter.ifIndex -IPAddress $HostIP -PrefixLength $PrefixLen | Out-Null
    Write-Host "Assigned $HostIP/$PrefixLen to vEthernet ($SwitchName)" -ForegroundColor Green
} else {
    Write-Host "$HostIP already assigned, skipping" -ForegroundColor Yellow
}

# ---- Section 5: Create the NAT ----
if (-not (Get-NetNat -Name $NatName -ErrorAction SilentlyContinue)) {
    New-NetNat -Name $NatName -InternalIPInterfaceAddressPrefix $NatPrefix | Out-Null
    Write-Host "Created NAT $NatName for $NatPrefix" -ForegroundColor Green
} else {
    Write-Host "NAT $NatName already exists, skipping" -ForegroundColor Yellow
}

# ---- Section 6: Verify ----
$ok = (Get-VMSwitch -Name $SwitchName) -and
      (Get-NetIPAddress -IPAddress $HostIP -ErrorAction SilentlyContinue) -and
      (Get-NetNat -Name $NatName -ErrorAction SilentlyContinue)

Get-VMSwitch -Name $SwitchName | Format-Table Name, SwitchType
Get-NetIPAddress -IPAddress $HostIP | Format-Table InterfaceAlias, IPAddress, PrefixLength
Get-NetNat -Name $NatName | Format-Table Name, InternalIPInterfaceAddressPrefix, Active

if ($ok) { Write-Host 'PASS: network ready' -ForegroundColor Green }
else     { Write-Host 'FAIL: check the output above' -ForegroundColor Red }
