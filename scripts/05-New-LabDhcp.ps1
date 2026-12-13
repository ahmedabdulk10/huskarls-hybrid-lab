#Requires -RunAsAdministrator
<#
  05-New-LabDhcp.ps1
  DHCP on DC01: role, authorization in AD, scope .100 to .200, options,
  CL01 reservation at .50, and DNS registration for clients.
  Safe to run twice.
#>

# ---- Section 1: Settings ----
$ErrorActionPreference = 'Stop'
$S = @{
    ServerFqdn = 'DC01.ad.huskarls.football'
    ServerIP   = '192.168.100.10'
    ScopeName  = 'NH-LAB Clients'
    ScopeId    = '192.168.100.0'
    Start      = '192.168.100.100'
    End        = '192.168.100.200'
    Mask       = '255.255.255.0'
    Router     = '192.168.100.1'
    Dns        = '192.168.100.10', '192.168.100.11'
    Domain     = 'ad.huskarls.football'
    ClientName = 'CL01'
    ClientIP   = '192.168.100.50'
    ClientMac  = '00-15-5D-64-01-50'
    SvcAccount = 'svc-dhcpdns'
}
$LocalCred  = Import-Clixml 'C:\Lab\secrets\LabAdmin.xml'
$DomainCred = [pscredential]::new('HUSKARLS\Administrator', $LocalCred.Password)
$ClientCred = [pscredential]::new('labadmin', $LocalCred.Password)

Invoke-Command -VMName 'DC01' -Credential $DomainCred -ArgumentList $S, $LocalCred.Password -ScriptBlock {
    param($S, $Password)
    $ErrorActionPreference = 'Stop'

    # ---- Section 2: Install the DHCP role ----
    if (-not (Get-WindowsFeature DHCP).Installed) {
        Install-WindowsFeature -Name DHCP -IncludeManagementTools | Out-Null
        netsh dhcp add securitygroups | Out-Null          # creates DHCP Administrators and DHCP Users groups
        Restart-Service DHCPServer
    }
    # Tells Server Manager the post install setup is done (clears the yellow flag)
    Set-ItemProperty 'HKLM:\SOFTWARE\Microsoft\ServerManager\Roles\12' -Name ConfigurationState -Value 2

    # ---- Section 3: Authorize the server in AD ----
    if (-not (Get-DhcpServerInDC | Where-Object IPAddress -eq $S.ServerIP)) {
        Add-DhcpServerInDC -DnsName $S.ServerFqdn -IPAddress $S.ServerIP
    }

    # ---- Section 4: Scope and options ----
    if (-not (Get-DhcpServerv4Scope -ScopeId $S.ScopeId -ErrorAction SilentlyContinue)) {
        Add-DhcpServerv4Scope -Name $S.ScopeName -StartRange $S.Start -EndRange $S.End -SubnetMask $S.Mask -State Active
    }
    Set-DhcpServerv4OptionValue -ScopeId $S.ScopeId -Router $S.Router -DnsServer $S.Dns -DnsDomain $S.Domain

    # ---- Section 5: Reservation for CL01 ----
    if (-not (Get-DhcpServerv4Reservation -ScopeId $S.ScopeId -ErrorAction SilentlyContinue | Where-Object ClientId -eq $S.ClientMac)) {
        Add-DhcpServerv4Reservation -ScopeId $S.ScopeId -IPAddress $S.ClientIP -ClientId $S.ClientMac -Name $S.ClientName -Description 'Lab workstation'
    }

    # ---- Section 6: DNS registration for clients ----
    # A service account owns the DNS records DHCP creates (best practice when DHCP runs on a DC)
    if (-not (Get-ADUser -Filter "SamAccountName -eq '$($S.SvcAccount)'")) {
        New-ADUser -Name $S.SvcAccount -SamAccountName $S.SvcAccount -AccountPassword $Password -Enabled $true `
            -PasswordNeverExpires $true -Description 'DHCP uses this account to register DNS records'
    }
    Set-DhcpServerDnsCredential -Credential ([pscredential]::new("HUSKARLS\$($S.SvcAccount)", $Password))
    Set-DhcpServerv4DnsSetting -DynamicUpdates Always -DeleteDnsRROnLeaseExpiry $true
    Restart-Service DHCPServer
}
Write-Host 'DHCP configured on DC01' -ForegroundColor Green

# ---- Section 7: Verify (settings on DC01, then a real lease on CL01) ----
$c = Invoke-Command -VMName 'DC01' -Credential $DomainCred -ArgumentList $S -ScriptBlock {
    param($S)
    $scope = Get-DhcpServerv4Scope -ScopeId $S.ScopeId
    $opt   = Get-DhcpServerv4OptionValue -ScopeId $S.ScopeId
    [pscustomobject]@{
        Service     = (Get-Service DHCPServer).Status -eq 'Running'
        Authorized  = [bool](Get-DhcpServerInDC | Where-Object IPAddress -eq $S.ServerIP)
        Scope       = $scope.State -eq 'Active' -and "$($scope.StartRange)" -eq $S.Start -and "$($scope.EndRange)" -eq $S.End
        Router      = ($opt | Where-Object OptionId -eq 3).Value -contains $S.Router
        Dns         = @(($opt | Where-Object OptionId -eq 6).Value).Count -eq 2
        Reservation = [bool](Get-DhcpServerv4Reservation -ScopeId $S.ScopeId | Where-Object { "$($_.IPAddress)" -eq $S.ClientIP })
        DnsUpdates  = (Get-DhcpServerv4DnsSetting).DynamicUpdates -eq 'Always'
    }
}
$clientIP = Invoke-Command -VMName 'CL01' -Credential $ClientCred -ScriptBlock {
    ipconfig /release | Out-Null
    ipconfig /renew   | Out-Null
    (Get-NetIPAddress -AddressFamily IPv4 | Where-Object IPAddress -like '192.168.100.*').IPAddress
}

$checks = [ordered]@{
    'DHCP service running'            = $c.Service
    'DC01 authorized in AD'           = $c.Authorized
    'Scope .100 to .200 active'       = $c.Scope
    'Gateway option is 192.168.100.1' = $c.Router
    'DNS option lists both DCs'       = $c.Dns
    'CL01 reservation at .50'         = $c.Reservation
    'DNS dynamic updates on'          = $c.DnsUpdates
    "CL01 leased $($S.ClientIP)"      = $clientIP -eq $S.ClientIP
}
$checks.GetEnumerator() | ForEach-Object {
    $r = if ($_.Value) { 'PASS' } else { 'FAIL' }
    Write-Host ("{0,-4}  {1}" -f $r, $_.Key) -ForegroundColor $(if ($_.Value) { 'Green' } else { 'Red' })
}

if ($checks.Values -notcontains $false) {
    foreach ($vm in 'DC01', 'DC02') {
        if (-not (Get-VMSnapshot -VMName $vm -Name '05 DHCP' -ErrorAction SilentlyContinue)) {
            Checkpoint-VM -Name $vm -SnapshotName '05 DHCP'
        }
    }
    Write-Host "ALL PASS. Checkpoint '05 DHCP' taken on DC01 and DC02." -ForegroundColor Green
}
