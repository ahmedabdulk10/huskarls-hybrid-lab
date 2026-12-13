# Part 1: What each step does and why

The on prem side of the lab is built by PowerShell scripts, one step at a time. This page explains each step the way I would explain it to someone who runs a business and does not work in IT.

Every step has the same four parts: the script (click it to read the code), a plain explanation, the main commands and what they mean, and why a business should care.

## Step 1. The network

**Script:** [`01-New-LabNetwork.ps1`](../scripts/01-New-LabNetwork.ps1)

**In plain terms.** Before you hire anyone, you need a building. This step creates a private office building for the lab's computers, with one guarded door to the outside world.

**What the script did.** It created a private network that only the lab's machines can use, gave the laptop the role of doorman, and let the machines inside reach the internet through that one door.

| Main command | What it means |
|---|---|
| `New-VMSwitch` | Build the private network the machines plug into |
| `New-NetIPAddress` | Give the doorman an address so the machines know where the exit is |
| `New-NetNat` | Let machines inside reach the internet while staying hidden from it |

**Why a business cares.** Company machines can get updates from the internet, but nothing on the internet can reach in.

## Step 2. The computers

**Scripts:** [`02-New-LabVMs.ps1`](../scripts/02-New-LabVMs.ps1), [`02b-Test-LabVMs.ps1`](../scripts/02b-Test-LabVMs.ps1), [`02c-Set-LabPassword.ps1`](../scripts/02c-Set-LabPassword.ps1)

**In plain terms.** This is buying four computers and setting each one up, except nobody sits through the setup screens. Three are servers and one is a staff computer.

**What the script did.** It installed Windows on four virtual machines (computers that exist as software inside the laptop), named each one, set the administrator password, and saved a restore point for each. The second script checks that all four match the plan. The third changes the administrator password everywhere at once.

| Main command | What it means |
|---|---|
| `dism /Apply-Image` | Copy a fresh Windows installation onto a disk |
| `New-VM` | Create a virtual computer |
| `Set-VMFirmware` and `Enable-VMTPM` | Turn on the security features modern Windows requires |
| `Checkpoint-VM` | Save a restore point to roll back to if something goes wrong |

**Why a business cares.** Setting up one computer by hand takes an hour. Setting up fifty the same way, with no mistakes, takes automation.

## Step 3. The first domain controller

**Script:** [`03-New-LabForest.ps1`](../scripts/03-New-LabForest.ps1)

**In plain terms.** A domain controller is the front desk of the company. Every time someone signs in, it checks their badge. This step opens that front desk and creates the company directory.

**What the script did.** It gave the first server a permanent address, installed Active Directory (the directory of every person and computer in the company), and set up DNS (the phone book that turns names into addresses).

| Main command | What it means |
|---|---|
| `Install-WindowsFeature AD-Domain-Services` | Install the directory software |
| `Install-ADDSForest` | Create the company directory, brand new |
| `Set-DnsServerForwarder` | Tell the phone book where to ask about names outside the company |
| `Add-DnsServerPrimaryZone` | Add a reverse phone book, from address back to name |

**Why a business cares.** One directory means one account per person, one place to turn access on, and one place to turn it off.

## Step 4. The second domain controller

**Script:** [`04-New-LabDC02.ps1`](../scripts/04-New-LabDC02.ps1)

**In plain terms.** One front desk is a single point of failure. This step opens a second one that holds an identical copy of the directory.

**What the script did.** It turned the second server into another domain controller, had it copy the directory from the first, and set the two to keep each other up to date. It then confirmed the copies match.

| Main command | What it means |
|---|---|
| `Install-ADDSDomainController` | Add a second front desk with a full copy of the directory |
| `Set-DnsClientServerAddress` | Point each server at the other as a backup phone book |
| `repadmin /syncall` | Make the two copy changes to each other right now |
| `repadmin /showrepl` | Report whether the copying is healthy |

**Why a business cares.** If one server fails on a Monday morning, people still sign in and work.

## Step 5. Handing out addresses

**Script:** [`05-New-LabDhcp.ps1`](../scripts/05-New-LabDhcp.ps1)

**In plain terms.** Every device needs an address on the network, like a desk number. DHCP is the office manager who hands them out so nobody has to type one in.

**What the script did.** It set up the service that gives each device an address, tells it where the exit and the phone book are, and reserves a fixed address for the staff computer.

| Main command | What it means |
|---|---|
| `Add-DhcpServerInDC` | Register this server as the approved one, so a rogue device cannot hand out addresses |
| `Add-DhcpServerv4Scope` | Define the range of addresses available |
| `Set-DhcpServerv4OptionValue` | Tell every device where the exit and the phone book are |
| `Add-DhcpServerv4Reservation` | Hold one specific address for one specific computer |

**Why a business cares.** A new laptop works the moment it is plugged in, with no technician needed.

## Step 6. The org chart and the key rings

**Scripts:** [`06-New-LabDirectory.ps1`](../scripts/06-New-LabDirectory.ps1), [`New-LabStructure.ps1`](../scripts/New-LabStructure.ps1), [`New-LabUsers.ps1`](../scripts/New-LabUsers.ps1), [`users.csv`](../scripts/users.csv)

**In plain terms.** This step loads the org chart: 30 people, five departments, who reports to whom. It also sets up key rings. Nobody gets a key to a room in their own name. Your department has a key ring, and joining the department gives you its keys.

**What the script did.** It created a folder for each department in the directory, created the groups (the key rings), and then read a spreadsheet of staff and created an account for each person with their title, department and manager.

| Main command | What it means |
|---|---|
| `New-ADOrganizationalUnit` | Create a folder for a department |
| `New-ADGroup` | Create a key ring |
| `Import-Csv` | Read the staff spreadsheet |
| `New-ADUser` | Create an account for one person |
| `Add-ADGroupMember` | Put a person on their department's key ring |

**Why a business cares.** When someone changes departments, IT changes one key ring. Nobody has to remember every room that person could open.

## Step 7. The file server

**Script:** [`07-New-LabFileServer.ps1`](../scripts/07-New-LabFileServer.ps1)

**In plain terms.** This is the filing room. Each department has a locked cabinet, and there is one shared cabinet for everyone. Medical has the strictest lock: coaches are barred by name of their department.

**What the script did.** It added the third server to the company directory, created a shared folder for each department, and set who can open each one. Access goes to key rings only, never to individuals. Coaches are explicitly blocked from Medical.

| Main command | What it means |
|---|---|
| `Add-Computer` | Enroll this server in the company directory |
| `New-SmbShare` | Make a folder reachable over the network |
| `icacls` | Set who may open, change or is barred from a folder |
| `New-FsrmQuota` | Track how much space each department uses |

**Why a business cares.** Sensitive records stay with the people who are allowed to see them, and you can prove who has access by reading one list.

## Step 8. The company rulebook

**Script:** [`08-New-LabGPOs.ps1`](../scripts/08-New-LabGPOs.ps1)

**In plain terms.** Group Policy is a rulebook that every company computer reads and follows by itself. This step writes three rules: lock down staff computers, lock down servers, and give each person the shared drives for their department.

**What the script did.** It created the three policies and attached each to the right part of the directory. The firewall policies block incoming traffic unless a rule allows it. The drive policy checks which key rings you are on and shows you the matching drives.

| Main command | What it means |
|---|---|
| `New-GPO` | Write a new policy |
| `New-GPLink` | Attach the policy to a department or a type of computer |
| `Set-NetFirewallProfile` | Turn the firewall on and block incoming traffic by default |
| `New-NetFirewallRule` | Allow one specific kind of traffic through |

**Why a business cares.** A setting is decided once and applied to every machine. Nobody visits desks, and nobody can quietly switch it off.

## Step 9. The safety nets

**Script:** [`09-Set-LabRecovery.ps1`](../scripts/09-Set-LabRecovery.ps1)

**In plain terms.** Two safety nets for two kinds of accident. A recycle bin for the day someone deletes the wrong account, and a full backup for the day a server dies.

**What the script did.** It turned on the directory's recycle bin, added a separate backup disk to the first server, and took a complete backup of the directory onto it.

| Main command | What it means |
|---|---|
| `Enable-ADOptionalFeature` | Turn on the recycle bin for deleted accounts |
| `Add-VMHardDiskDrive` | Attach a separate disk, so the backup does not sit on the disk it protects |
| `wbadmin start systemstatebackup` | Take a full backup of the directory and the server's core settings |

**Why a business cares.** A deleted account comes back in seconds with everything intact. A dead server can be rebuilt.

## Step 10. The first staff computer

**Script:** [`10-Join-LabClient.ps1`](../scripts/10-Join-LabClient.ps1)

**In plain terms.** This is handing a new employee their laptop. The computer joins the company, picks up the rulebook, and then the script tests it the way a real user would.

**What the script did.** It enrolled the staff computer in the directory, applied the policies, and then tried to open shared folders as a coach and as a doctor. The coach gets into Coaching and is refused at Medical. The doctor gets into Medical.

| Main command | What it means |
|---|---|
| `Add-Computer` | Enroll this computer in the company directory |
| `gpupdate` | Read the rulebook now |
| `New-PSDrive` | Try to open a shared folder as a specific person |

**Why a business cares.** The access rules are tested from the user's side, including the case where someone must be turned away.

## Step 11. The inspection

**Script:** [`11-Test-Lab.ps1`](../scripts/11-Test-Lab.ps1)

**In plain terms.** A building inspector with a checklist of 28 items. It changes nothing. It only looks and reports pass or fail.

**What the script did.** It asked every machine a set of questions: are the two front desks in sync, does the phone book answer on both servers, are addresses being handed out, can the right people open the right folders, did the rulebook apply, do the safety nets exist.

| Main command | What it means |
|---|---|
| `Invoke-Command` | Ask a question on another machine |
| `repadmin /showrepl` | Check the two directory copies are in sync |
| `Resolve-DnsName` | Check the phone book gives the right answer |
| `Get-NetFirewallRule` | Check the firewall rules arrived from the rulebook |

**Why a business cares.** "It works" is a claim. A checklist that passes is evidence, and it can be run again after any change.

## Step 12. Cleaning up

**Script:** [`12-Remove-LabUnattend.ps1`](../scripts/12-Remove-LabUnattend.ps1)

**In plain terms.** Shredding the setup notes. The automatic setup in step 2 used an instruction file that can hold the administrator password. It is no longer needed, so it goes.

**What the script did.** On each machine it checked whether a password was still readable in that file, deleted the file, and confirmed it was gone. Windows had already removed the password on all four. The file was deleted anyway.

| Main command | What it means |
|---|---|
| `Get-Content` | Read the file to check what is in it |
| `Remove-Item` | Delete it |
| `Test-Path` | Confirm it is gone |

**Why a business cares.** Automation that handles a password must clean up after itself, and the cleanup must be checked.

## Latest inspection result

| Area | Check | Result |
|---|---|---|
| VMs | DC01, DC02, FS01 and CL01 are running | PASS |
| Replication | Domain has 2 DCs, both global catalogs | PASS |
| Replication | Replication links exist with 0 failures | PASS |
| Replication | Same user count on DC01 and DC02 (30) | PASS |
| Replication | DC02 services up and SYSVOL shared | PASS |
| DNS | Both DNS servers answer all 4 host records | PASS |
| DNS | Both DNS servers list both DCs in the SRV records | PASS |
| DNS | Reverse lookup zone exists | PASS |
| DNS | Forwarders resolve internet names | PASS |
| DHCP | Service running and authorized in AD | PASS |
| DHCP | Scope is active | PASS |
| DHCP | CL01 holds its reserved lease | PASS |
| Shares | 5 shares with access based enumeration | PASS |
| Shares | Coach can open Coaching and Team Shared | PASS |
| Shares | Coach is blocked from Medical | PASS |
| Shares | Doctor can open Medical | PASS |
| GPO | All 3 GPOs linked to their OUs | PASS |
| GPO | FS01 applied 4 server firewall rules | PASS |
| GPO | CL01 applied 2 workstation firewall rules | PASS |
| GPO | Firewall on for all profiles | PASS |
| GPO | Firewall logging on | PASS |
| Drive maps | Drive Maps GPO holds all 5 drives | PASS |
| Drive maps | Drive Maps GPO applied to the coach on CL01 | PASS |
| Recovery | AD Recycle Bin enabled | PASS |
| Recovery | DC01 system state backup exists | PASS |

Run on December 13, 2026. 28 of 28 checks passed (the four VM checks are shown here as one row).
