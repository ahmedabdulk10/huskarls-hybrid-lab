# NorthVillage Huskarls Hybrid Identity Lab

A hybrid identity environment for a fictional pro football team, built on one laptop. 30 staff live in Active Directory, sync to Microsoft Entra ID with one password for both, and sign in from a hybrid joined PC. Access follows department groups, and one rule holds everywhere: medical data is for medical staff only.

I built it to show the work of an identity engineer from start to finish: the directory, the sync, the access rules, and the joiner, mover, leaver cycle, with everything that broke along the way.

The NorthVillage Huskarls are made up. This project has no connection to any real team or league.

![Network diagram of the lab](docs/network-diagram.svg)

## Status

| Part | What it covers | Status |
|---|---|---|
| 1 | On prem build with PowerShell | Done. 28 of 28 health checks pass |
| 2 | GUI walkthrough of every console | Done. 37 screenshots |
| 3a | Entra tenant, break glass accounts, custom domain, UPN suffix | Done |
| 3b | Entra Connect Sync with password hash sync | Done. 30 staff and 16 groups synced. Password writeback enabled, tested in 3d |
| 3c | Hybrid join of the Windows client | Done. Verified with dsregcmd |
| 3d | MFA methods, Conditional Access, PIM, self service password reset | In progress |
| 3e to 3g | Okta, Azure, lifecycle scripts | Planned |
| Demos | Recycle Bin restore | Done |
| Demos | Joiner, mover, leaver. DC failover | Planned |

## The company

The Huskarls have five departments: Front Office, Football Ops, Coaching, Scouting and Medical. There are 30 staff with job titles and a reporting chain up to the Team President.

One rule drives the access design: medical data is for medical staff only. Coaches are blocked from it, even by mistake.

## The environment

| Server | Role | Address |
|---|---|---|
| DC01 | Domain controller, DNS, DHCP | 192.168.100.10 |
| DC02 | Domain controller, DNS | 192.168.100.11 |
| FS01 | File server | 192.168.100.20 |
| CL01 | Windows 11 Enterprise client | 192.168.100.50 (DHCP reservation) |

* Domain: `ad.huskarls.football` (NetBIOS name HUSKARLS)
* Network: one internal Hyper-V switch with NAT, 192.168.100.0/24
* Servers run Windows Server 2025. All VMs are Generation 2 with Secure Boot. The client has a virtual TPM.

## What is built

* **Two domain controllers** that replicate with each other. Both are global catalogs and both run DNS, so sign in keeps working if one is down.
* **DNS** stored in Active Directory, with secure dynamic updates, forwarders and a reverse lookup zone.
* **DHCP** authorized in AD, with a scope, a reservation for the client and DNS registration through a dedicated service account.
* **30 users from a CSV**, placed in department OUs with titles and managers.
* **Access by groups (AGDLP).** Users go in department groups. Department groups go in resource groups. Only resource groups get folder permissions.
* **Five file shares** with inheritance removed, access based enumeration and an explicit deny that keeps coaches out of Medical.
* **Three Group Policy Objects.** A firewall policy for workstations, a firewall policy for servers (both default deny inbound with logging), and drive maps with item level targeting.
* **Two recovery layers.** The AD Recycle Bin for deleted objects, and a system state backup of DC01 on a separate disk.

Mapped drives follow department: F: Football Ops, M: Medical, S: Scouting, K: Coaching, and T: Team Shared for everyone.

## Proof

One computer, one drive map policy, two different people.

| Coach | Doctor |
|---|---|
| ![Coach sees K: and T:](docs/screenshots/31-cl01-coach-drives.png) | ![Doctor sees M: and T:](docs/screenshots/33-cl01-doctor-drives.png) |

The coach has no Medical drive. If he types the path by hand, the permission still refuses him.

![Coach refused on the Medical share](docs/screenshots/32-cl01-coach-blocked-medical.png)

That refusal comes from the folder's permission list: groups only, inheritance off, and one deny entry for coaches.

![NTFS permissions on the Medical folder](docs/screenshots/22-fs-ntfs-medical.png)

Every console, with what it shows and what I found, is in the [Part 2 walkthrough](docs/part2-gui-walkthrough.md).

### One password, two places

Staff have one password, and it is managed on prem. I reset a user's password in Active Directory and changed nothing in the cloud. Minutes later Microsoft refused the old password and accepted the new one.

| Old password | New password |
|---|---|
| ![Old password refused in the cloud](docs/screenshots/53-entra-old-password-rejected.png) | ![New password accepted in the cloud](docs/screenshots/54-entra-new-password-accepted.png) |

The staff PC is known to both directories at once. `AzureAdJoined` and `DomainJoined` both say YES, which is what hybrid joined means.

![dsregcmd shows the PC is hybrid joined](docs/screenshots/57-cl01-dsregcmd-status.png)

The full story, step by step, is in the [Part 3 walkthrough](docs/part3-hybrid-and-cloud.md).

## The PowerShell scripts

The whole on prem side can be rebuilt from the `scripts` folder. Run them in order from an elevated PowerShell 7 window on the Hyper-V host. Each one is safe to run twice, explains itself in comments, and ends with pass or fail checks.

| Script | What it does |
|---|---|
| `01-New-LabNetwork.ps1` | Creates the internal switch, the host gateway address and NAT |
| `02-New-LabVMs.ps1` | Builds all four VMs from the ISOs with unattended setup |
| `02b-Test-LabVMs.ps1` | Checks the VMs match the design |
| `02c-Set-LabPassword.ps1` | Changes the lab admin password on every VM |
| `03-New-LabForest.ps1` | Promotes DC01 as the first domain controller of a new forest |
| `04-New-LabDC02.ps1` | Promotes DC02 as a second domain controller and checks replication |
| `05-New-LabDhcp.ps1` | Sets up DHCP on DC01 |
| `06-New-LabDirectory.ps1` | Runs the two scripts below on DC01 and verifies the result |
| `New-LabStructure.ps1` | Creates the OUs and security groups |
| `New-LabUsers.ps1` | Creates users from `users.csv` |
| `07-New-LabFileServer.ps1` | Joins FS01 and builds the shares and permissions |
| `08-New-LabGPOs.ps1` | Creates the firewall and drive map GPOs |
| `09-Set-LabRecovery.ps1` | Enables the AD Recycle Bin and takes a system state backup |
| `10-Join-LabClient.ps1` | Joins CL01 and tests share access as real users |
| `11-Test-Lab.ps1` | Health check for the whole lab |
| `12-Remove-LabUnattend.ps1` | Hardening. Deletes the setup answer file from every VM and verifies it is gone |
| `13-Set-LabUpnSuffix.ps1` | Adds `huskarls.football` as a UPN suffix and switches the staff accounts to it, ready for sync |
| `14-New-LabAllStaffGroup.ps1` | Creates the all staff group that Conditional Access and app assignment use in the cloud |

The health check covers replication between the domain controllers, DNS on each server separately, DHCP, share access as real users (including a case that must be refused), Group Policy, drive maps and recovery. The latest run passed 28 of 28.

Passwords are never in this repo. The scripts read one encrypted file that lives outside it.

## Things that broke and what I learned

The build did not go clean the first time. These are the problems I hit and how I found the cause.

* **The AD cmdlets failed right after promotion.** Active Directory Web Services had stopped on first boot. I started it and set it to start automatically.
* **Domain controller locator records were missing from DNS.** The AD integrated zones never loaded, so Netlogon had nowhere to register its SRV records. I recreated the zones with secure updates and registered again. Lesson: a domain controller is only as healthy as its DNS.
* **The second DC promotion looked stuck.** I read `dcpromo.log` and saw the promotion had already finished. Only the reboot was missing. Lesson: read the log before guessing.
* **The file server could not register in DNS (event 8018).** DHCP had registered a record for it earlier under its service account. With secure updates only the owner of a record can change it. I removed the stale record and lease. Lesson: give servers static addresses before DHCP goes live.
* **A test said a coach could read Medical.** The control was fine. My test was returning two answers and reading them as a yes. I rewrote it to do one real read and return one answer. Lesson: test the deny case, and test your tests.
* **Server Manager could not read one domain controller.** The task details named the cause: the WinRM reply was 515 KB and the default limit is 500 KB. I raised the limit and it cleared. Lesson: the error message usually contains the answer, so read it before changing anything.
* **Unattended setup leaves its answer file behind.** The file that names the computer and sets the admin password on first boot stays in `C:\Windows\Panther`. A review of this repo pointed that out. I added a check that inspects the file, deletes it on every VM and confirms it is gone. The check showed Windows had already scrubbed the password on all four VMs, which I now know instead of assume. Lesson: automation that handles a password needs a cleanup step, and the cleanup needs a check.
* **Entra Connect failed with "Invalid Credentials" on the directory page.** My admin password was fine. The wizard created its service account on one domain controller and then tried to sign in with it on the other before replication had copied it across. I forced replication, confirmed the account existed on both, and ran the wizard again. Lesson: with two domain controllers, "invalid credentials" can mean "this DC has not heard of that account yet".
* **A personal Microsoft account makes a poor tenant owner.** The Entra admin center only opened with the tenant name in the address, and the Microsoft 365 admin center refused the account outright, which blocked starting a license trial. I created a named cloud only admin on the onmicrosoft domain and used that. Lesson: admin work belongs to work accounts made for it, kept separate from the synced staff accounts and from the emergency accounts.
* **A downloaded script would not run.** Windows marks downloaded files, and the RemoteSigned execution policy blocks unsigned scripts that carry the mark. I cleared the mark on that one file with `Unblock-File` and left the policy alone.

## More detail

* [Part 1: what each step does and why](docs/part1-what-and-why.md)
* [Part 2: GUI walkthrough with screenshots](docs/part2-gui-walkthrough.md)
* [Part 3: hybrid identity and the cloud, step by step](docs/part3-hybrid-and-cloud.md)

## About

Built by Ahmed Abdulkadir as a portfolio project while studying for AZ-104.
