#Requires -RunAsAdministrator
<#
  02b-Test-LabVMs.ps1
  Double checks what script 2 built. Changes nothing, only reads and reports.
#>

# ---- Section 1: What each VM should look like ----
$Expected = @(
    @{ Name = 'DC01'; Memory = 4GB; Client = $false }
    @{ Name = 'DC02'; Memory = 4GB; Client = $false }
    @{ Name = 'FS01'; Memory = 4GB; Client = $false }
    @{ Name = 'CL01'; Memory = 6GB; Client = $true  }
)
$SwitchName = 'NH-LAB'
$ClientMac  = '00155D640150'
$Cred       = Import-Clixml 'C:\Lab\secrets\LabAdmin.xml'
$Results    = @()

function Add-Result ($VM, $Check, $Pass) {
    $script:Results += [pscustomobject]@{ VM = $VM; Check = $Check; Result = if ($Pass) { 'PASS' } else { 'FAIL' } }
}

# ---- Section 2: Check each VM ----
foreach ($e in $Expected) {
    $vm = Get-VM -Name $e.Name -ErrorAction SilentlyContinue
    if (-not $vm) { Add-Result $e.Name 'VM exists' $false; continue }

    $fw  = Get-VMFirmware -VMName $e.Name
    $nic = Get-VMNetworkAdapter -VMName $e.Name

    Add-Result $e.Name 'Running'                   ($vm.State -eq 'Running')
    Add-Result $e.Name 'Generation 2'              ($vm.Generation -eq 2)
    Add-Result $e.Name 'Secure Boot on'            ($fw.SecureBoot -eq 'On')
    Add-Result $e.Name "Memory $($e.Memory/1GB)GB" ($vm.MemoryStartup -eq $e.Memory)
    Add-Result $e.Name '2 vCPUs'                   ($vm.ProcessorCount -eq 2)
    Add-Result $e.Name "On switch $SwitchName"     ($nic.SwitchName -eq $SwitchName)
    Add-Result $e.Name 'Checkpoint 01 Clean install' [bool](Get-VMSnapshot -VMName $e.Name -Name '01 Clean install' -ErrorAction SilentlyContinue)

    if ($e.Client) {
        Add-Result $e.Name 'vTPM enabled'     ((Get-VMSecurity -VMName $e.Name).TpmEnabled)
        Add-Result $e.Name "MAC $ClientMac"   ($nic.MacAddress -eq $ClientMac)
        $user = [pscredential]::new('labadmin', $Cred.Password)
    } else {
        $user = $Cred
    }

    # Ask Windows inside the VM for its own name (proves setup and password worked)
    $name = Invoke-Command -VMName $e.Name -Credential $user -ScriptBlock { $env:COMPUTERNAME } -ErrorAction SilentlyContinue
    Add-Result $e.Name 'Signs in, name matches' ($name -eq $e.Name)
}

# ---- Section 3: Report ----
$Results | Format-Table -AutoSize
$fails = @($Results | Where-Object Result -eq 'FAIL').Count
if ($fails -eq 0) { Write-Host "ALL PASS ($($Results.Count) checks)" -ForegroundColor Green }
else              { Write-Host "$fails check(s) failed" -ForegroundColor Red }
