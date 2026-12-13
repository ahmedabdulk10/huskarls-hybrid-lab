#Requires -RunAsAdministrator
<#
  02-New-LabVMs.ps1
  Builds DC01, DC02, FS01 and CL01 from the ISOs with no clicking.
  How: apply Windows from each ISO into a base VHDX once, copy it per VM,
  drop an unattend.xml inside each copy, then create and start the VMs.
  Safe to run twice: existing base disks and VMs are skipped.
#>

# ---- Section 1: Settings ----
$SwitchName = 'NH-LAB'
$VmRoot     = 'C:\Lab\VMs'
$BaseRoot   = 'C:\Lab\Base'
$SecretFile = 'C:\Lab\secrets\LabAdmin.xml'
$TimeZone   = 'Central Standard Time'
$ClientMac  = '00155D640150'   # fixed MAC for CL01 so the DHCP reservation never breaks

$ServerIso  = 'C:\ISO\WS2025.iso'
$ClientIso  = 'C:\ISO\W11ENT.iso'
foreach ($iso in $ServerIso, $ClientIso) { if (-not (Test-Path $iso)) { throw "ISO not found: $iso" } }

$ServerBase = "$BaseRoot\Server2025.vhdx"
$ClientBase = "$BaseRoot\Win11Ent.vhdx"

$VMs = @(
    @{ Name = 'DC01'; Memory = 4GB; Base = $ServerBase; Client = $false }
    @{ Name = 'DC02'; Memory = 4GB; Base = $ServerBase; Client = $false }
    @{ Name = 'FS01'; Memory = 4GB; Base = $ServerBase; Client = $false }
    @{ Name = 'CL01'; Memory = 6GB; Base = $ClientBase; Client = $true  }
)

# ---- Section 2: Lab admin password (saved encrypted, outside the repo) ----
New-Item -ItemType Directory -Path $VmRoot, $BaseRoot, (Split-Path $SecretFile) -Force | Out-Null
if (-not (Test-Path $SecretFile)) {
    Get-Credential -UserName 'Administrator' -Message 'Lab admin password (used for all lab admin accounts)' |
        Export-Clixml -Path $SecretFile
}
$ServerCred = Import-Clixml -Path $SecretFile
$ClientCred = [pscredential]::new('labadmin', $ServerCred.Password)
$XmlPass    = [System.Security.SecurityElement]::Escape($ServerCred.GetNetworkCredential().Password)

# ---- Section 3: Build a base disk from an ISO (once per OS) ----
function New-BaseVhd ($IsoPath, $ImageMatch, $VhdPath) {
    if (Test-Path $VhdPath) { Write-Host "Base disk $VhdPath exists, skipping" -ForegroundColor Yellow; return }

    $iso   = Mount-DiskImage -ImagePath $IsoPath -PassThru
    $wim   = "$(($iso | Get-Volume).DriveLetter):\sources\install.wim"
    $image = Get-WindowsImage -ImagePath $wim | Where-Object ImageName -like $ImageMatch | Select-Object -First 1
    if (-not $image) { Dismount-DiskImage -ImagePath $IsoPath | Out-Null; throw "No image like '$ImageMatch' in $IsoPath" }
    Write-Host "Applying $($image.ImageName). This takes a few minutes..." -ForegroundColor Cyan

    # GPT disk: EFI boot partition (FAT32) plus the Windows partition (NTFS)
    $disk = New-VHD -Path $VhdPath -SizeBytes 127GB -Dynamic | Mount-VHD -Passthru | Initialize-Disk -PartitionStyle GPT -PassThru
    $efi  = New-Partition -DiskNumber $disk.Number -Size 260MB -GptType '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}'
    Format-Volume -Partition $efi -FileSystem FAT32 -Force -Confirm:$false | Out-Null
    $efi | Add-PartitionAccessPath -AssignDriveLetter
    $os   = New-Partition -DiskNumber $disk.Number -UseMaximumSize -AssignDriveLetter
    Format-Volume -Partition $os -FileSystem NTFS -NewFileSystemLabel 'Windows' -Confirm:$false | Out-Null

    $efiLetter = (Get-Partition -DiskNumber $disk.Number -PartitionNumber $efi.PartitionNumber).DriveLetter
    $osLetter  = (Get-Partition -DiskNumber $disk.Number -PartitionNumber $os.PartitionNumber).DriveLetter

    dism.exe /Apply-Image /ImageFile:$wim /Index:$($image.ImageIndex) /ApplyDir:"$($osLetter):\"
    bcdboot.exe "$($osLetter):\Windows" /s "$($efiLetter):" /f UEFI

    Dismount-VHD -Path $VhdPath
    Dismount-DiskImage -ImagePath $IsoPath | Out-Null
    Write-Host "Base disk ready: $VhdPath" -ForegroundColor Green
}

New-BaseVhd $ServerIso '*Standard*Desktop Experience*' $ServerBase
New-BaseVhd $ClientIso '*Enterprise*' $ClientBase

# ---- Section 4: The unattend answer file (name, time zone, admin, skip setup screens) ----
function Get-UnattendXml ($Name, $IsClient) {
    $localAccount = ''
    if ($IsClient) {
        $localAccount = @"
        <LocalAccounts>
          <LocalAccount wcm:action="add">
            <Name>labadmin</Name>
            <Group>Administrators</Group>
            <Password><Value>$XmlPass</Value><PlainText>true</PlainText></Password>
          </LocalAccount>
        </LocalAccounts>
"@
    }
    $c = 'processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS"'
@"
<?xml version="1.0" encoding="utf-8"?>
<unattend xmlns="urn:schemas-microsoft-com:unattend" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
  <settings pass="specialize">
    <component name="Microsoft-Windows-Shell-Setup" $c>
      <ComputerName>$Name</ComputerName>
      <TimeZone>$TimeZone</TimeZone>
    </component>
  </settings>
  <settings pass="oobeSystem">
    <component name="Microsoft-Windows-International-Core" $c>
      <InputLocale>en-US</InputLocale>
      <SystemLocale>en-US</SystemLocale>
      <UILanguage>en-US</UILanguage>
      <UserLocale>en-US</UserLocale>
    </component>
    <component name="Microsoft-Windows-Shell-Setup" $c>
      <OOBE>
        <HideEULAPage>true</HideEULAPage>
        <HideOnlineAccountScreens>true</HideOnlineAccountScreens>
        <HideLocalAccountScreen>true</HideLocalAccountScreen>
        <HideWirelessSetupInOOBE>true</HideWirelessSetupInOOBE>
        <ProtectYourPC>3</ProtectYourPC>
      </OOBE>
      <UserAccounts>
        <AdministratorPassword><Value>$XmlPass</Value><PlainText>true</PlainText></AdministratorPassword>
$localAccount
      </UserAccounts>
    </component>
  </settings>
</unattend>
"@
}

function Set-Unattend ($VhdPath, $Xml) {
    $disk = Mount-VHD -Path $VhdPath -Passthru | Get-Disk
    $os   = Get-Partition -DiskNumber $disk.Number | Where-Object Type -eq 'Basic'
    if (-not $os.DriveLetter) {
        $os | Add-PartitionAccessPath -AssignDriveLetter
        $os = Get-Partition -DiskNumber $disk.Number -PartitionNumber $os.PartitionNumber
    }
    $panther = "$($os.DriveLetter):\Windows\Panther"
    New-Item -ItemType Directory -Path $panther -Force | Out-Null
    Set-Content -Path "$panther\unattend.xml" -Value $Xml -Encoding UTF8
    Dismount-VHD -Path $VhdPath
}

# ---- Section 5: Create and start each VM ----
foreach ($v in $VMs) {
    if (Get-VM -Name $v.Name -ErrorAction SilentlyContinue) { Write-Host "$($v.Name) exists, skipping" -ForegroundColor Yellow; continue }

    $vhd = "$VmRoot\$($v.Name)\$($v.Name).vhdx"
    New-Item -ItemType Directory -Path (Split-Path $vhd) -Force | Out-Null
    Copy-Item -Path $v.Base -Destination $vhd
    Set-Unattend $vhd (Get-UnattendXml $v.Name $v.Client)

    New-VM -Name $v.Name -Generation 2 -MemoryStartupBytes $v.Memory -VHDPath $vhd -SwitchName $SwitchName -Path $VmRoot | Out-Null
    Set-VM -Name $v.Name -ProcessorCount 2 -StaticMemory -AutomaticCheckpointsEnabled $false
    Set-VMFirmware -VMName $v.Name -EnableSecureBoot On -SecureBootTemplate MicrosoftWindows

    if ($v.Client) {
        Set-VMKeyProtector -VMName $v.Name -NewLocalKeyProtector
        Enable-VMTPM -VMName $v.Name
        Set-VMNetworkAdapter -VMName $v.Name -StaticMacAddress $ClientMac
    }

    Start-VM -Name $v.Name
    Write-Host "Created and started $($v.Name)" -ForegroundColor Green
}

# ---- Section 6: Wait for setup to finish, then checkpoint ----
foreach ($v in $VMs) {
    $cred = if ($v.Client) { $ClientCred } else { $ServerCred }
    Write-Host "Waiting for $($v.Name) to finish setup..."
    $deadline = (Get-Date).AddMinutes(25)
    do {
        Start-Sleep -Seconds 20
        $name = Invoke-Command -VMName $v.Name -Credential $cred -ScriptBlock { $env:COMPUTERNAME } -ErrorAction SilentlyContinue
    } until ($name -or (Get-Date) -gt $deadline)

    if ($name -eq $v.Name) {
        if (-not (Get-VMSnapshot -VMName $v.Name -Name '01 Clean install' -ErrorAction SilentlyContinue)) {
            Checkpoint-VM -Name $v.Name -SnapshotName '01 Clean install'
        }
        Write-Host "PASS: $($v.Name) is up, checkpoint '01 Clean install' taken" -ForegroundColor Green
    } else {
        Write-Host "FAIL: $($v.Name) did not answer. Open it in Hyper-V Manager and look at the screen." -ForegroundColor Red
    }
}
