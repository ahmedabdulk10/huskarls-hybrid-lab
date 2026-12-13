#Requires -RunAsAdministrator
<#
  02c-Set-LabPassword.ps1
  Changes the lab admin password on every VM and in C:\Lab\secrets.
  Use only before DC01 is promoted (local accounts still exist on every VM).
#>

# ---- Section 1: Old and new password ----
$SecretFile = 'C:\Lab\secrets\LabAdmin.xml'
$Old = Import-Clixml -Path $SecretFile
$New = Get-Credential -UserName 'Administrator' -Message 'New lab password: 12+ characters with upper, lower, number AND symbol'

# ---- Section 2: Change it inside each VM ----
foreach ($vm in 'DC01', 'DC02', 'FS01', 'CL01') {
    $user = if ($vm -eq 'CL01') { 'labadmin' } else { 'Administrator' }
    Invoke-Command -VMName $vm -Credential ([pscredential]::new($user, $Old.Password)) -ArgumentList $New.Password -ErrorAction Stop -ScriptBlock {
        param($Password)
        Get-LocalUser | Where-Object Name -in 'Administrator', 'labadmin' | Set-LocalUser -Password $Password
    }
    Write-Host "PASS: password changed on $vm" -ForegroundColor Green
}

# ---- Section 3: Save the new password ----
$New | Export-Clixml -Path $SecretFile -Force
Write-Host "Saved new password to $SecretFile" -ForegroundColor Green
