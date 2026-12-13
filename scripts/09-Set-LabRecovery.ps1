#Requires -RunAsAdministrator
<#
  09-Set-LabRecovery.ps1
  Two recovery layers for AD: the AD Recycle Bin (undo a deleted object)
  and a system state backup of DC01 on its own backup disk (rebuild a DC).
  Safe to run twice.
#>

# ---- Section 1: Settings ----
$ErrorActionPreference = 'Stop'
$VMName     = 'DC01'
$BackupVhd  = 'C:\Lab\VMs\DC01\DC01-Backup.vhdx'
$LocalCred  = Import-Clixml 'C:\Lab\secrets\LabAdmin.xml'
$DomainCred = [pscredential]::new('HUSKARLS\Administrator', $LocalCred.Password)

# ---- Section 2: Enable the AD Recycle Bin (forest wide, cannot be turned off again) ----
Invoke-Command -VMName $VMName -Credential $DomainCred -ScriptBlock {
    $ErrorActionPreference = 'Stop'
    if (-not (Get-ADOptionalFeature 'Recycle Bin Feature').EnabledScopes) {
        Enable-ADOptionalFeature 'Recycle Bin Feature' -Scope ForestOrConfigurationSet -Target (Get-ADForest).Name -Confirm:$false
    }
}
Write-Host 'AD Recycle Bin enabled' -ForegroundColor Green

# ---- Section 3: Add a separate backup disk to DC01 (a backup must not live on the disk it protects) ----
if (@(Get-VMHardDiskDrive -VMName $VMName).Count -lt 2) {
    New-VHD -Path $BackupVhd -SizeBytes 60GB -Dynamic | Out-Null
    Add-VMHardDiskDrive -VMName $VMName -Path $BackupVhd
}
Invoke-Command -VMName $VMName -Credential $DomainCred -ScriptBlock {
    $ErrorActionPreference = 'Stop'
    $disk = Get-Disk | Where-Object PartitionStyle -eq 'RAW' | Select-Object -First 1
    if ($disk) {
        if ($disk.IsOffline) { Set-Disk -Number $disk.Number -IsOffline $false }
        Initialize-Disk -Number $disk.Number -PartitionStyle GPT
        New-Partition -DiskNumber $disk.Number -UseMaximumSize -DriveLetter E |
            Format-Volume -FileSystem NTFS -NewFileSystemLabel 'Backup' -Confirm:$false | Out-Null
    }
}
Write-Host 'Backup disk E: ready on DC01' -ForegroundColor Green

# ---- Section 4: Install Windows Server Backup and take the system state backup ----
Write-Host 'Taking the system state backup. This takes 15 to 30 minutes, progress shows below...' -ForegroundColor Cyan
Invoke-Command -VMName $VMName -Credential $DomainCred -ScriptBlock {
    $ErrorActionPreference = 'Stop'
    Install-WindowsFeature -Name Windows-Server-Backup | Out-Null
    if (-not (Get-WBBackupSet -ErrorAction SilentlyContinue)) {
        wbadmin start systemstatebackup -backupTarget:E: -quiet | Where-Object { $_ -match '%|completed|success|error|fail' }
    } else {
        Write-Host 'A backup already exists, skipping'
    }
}

# ---- Section 5: Verify, then checkpoint ----
$c = Invoke-Command -VMName $VMName -Credential $DomainCred -ScriptBlock {
    $summary = Get-WBSummary
    [pscustomobject]@{
        RecycleBin = [bool](Get-ADOptionalFeature 'Recycle Bin Feature').EnabledScopes
        Feature    = (Get-WindowsFeature Windows-Server-Backup).Installed
        Disk       = [bool](Get-Volume -DriveLetter E -ErrorAction SilentlyContinue)
        Backups    = @(Get-WBBackupSet -ErrorAction SilentlyContinue).Count
        LastResult = $summary.LastBackupResultHR
        LastTime   = $summary.LastSuccessfulBackupTime
        Folder     = Test-Path 'E:\WindowsImageBackup\DC01'
    }
}

$checks = [ordered]@{
    'AD Recycle Bin enabled'                = $c.RecycleBin
    'Windows Server Backup installed'       = $c.Feature
    'Backup disk E: present'                = $c.Disk
    'At least 1 backup set exists'          = $c.Backups -ge 1
    'Last backup finished with no error'    = $c.LastResult -eq 0 -and $c.LastTime
    'Backup files on E:\WindowsImageBackup' = $c.Folder
}
$checks.GetEnumerator() | ForEach-Object {
    $r = if ($_.Value) { 'PASS' } else { 'FAIL' }
    Write-Host ("{0,-4}  {1}" -f $r, $_.Key) -ForegroundColor $(if ($_.Value) { 'Green' } else { 'Red' })
}
Write-Host "Last successful backup: $($c.LastTime)"

if ($checks.Values -notcontains $false) {
    foreach ($vm in 'DC01', 'DC02') {
        if (-not (Get-VMSnapshot -VMName $vm -Name '09 Recovery' -ErrorAction SilentlyContinue)) {
            Checkpoint-VM -Name $vm -SnapshotName '09 Recovery'
        }
    }
    Write-Host "ALL PASS. Checkpoint '09 Recovery' taken on DC01 and DC02." -ForegroundColor Green
}
