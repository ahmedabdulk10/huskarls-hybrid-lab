# Part 1: What each step does and why

Short notes on every step of the on prem build, which is done with PowerShell. Each one says what was done, why it was done that way, and how I would explain it.

## Step 1. Network

**What.** An internal Hyper-V switch called NH-LAB. The host has 192.168.100.1 on it and runs NAT for 192.168.100.0/24.

**Why.** An internal switch keeps the lab's DHCP and DNS off my home network. NAT on the host still lets the VMs reach the internet for updates and for Entra later. The address plan stays the same wherever the laptop goes.

## Step 2. Virtual machines

**What.** Four Generation 2 VMs with Secure Boot. Windows is applied from the ISO straight into a virtual disk with DISM, and an unattend file sets the name, time zone and admin password on first boot.

**Why.** Offline image deployment is how imaging tools work, and it is much faster than clicking through setup four times. Each VM boots from a generalized image, so each one gets its own SID. The client has a virtual TPM because Windows 11 needs one.

## Step 3. First domain controller

**What.** DC01 gets a static address, the AD DS role, and a new forest called `ad.huskarls.football`. DNS is installed with it, plus forwarders and a reverse lookup zone.

**Why.** A domain controller needs a fixed address and must use a DNS server that holds the AD zones. The zones are stored in Active Directory, so they replicate with the directory and need no zone transfers. Secure dynamic updates mean only domain members can register records. Clients find domain controllers through SRV records that the Netlogon service registers.

## Step 4. Second domain controller

**What.** DC02 is promoted as an additional domain controller. Both are global catalogs and both run DNS. Each one points to its partner first and itself second for DNS.

**Why.** Active Directory uses multi master replication, so either server can handle sign in and name lookups alone. Pointing DNS at the partner first means neither server depends only on its own DNS service at boot. Replication health is checked with `repadmin`.

## Step 5. DHCP

**What.** DHCP on DC01, authorized in AD. One scope from .100 to .200, options for gateway, DNS servers and domain name, and a reservation that gives CL01 the address .50.

**Why.** A Windows DHCP server in a domain will not lease addresses until it is authorized, which blocks rogue servers. The reservation gives the client a predictable address without a static setting on the machine. DHCP registers client records in DNS through a dedicated low privilege service account, because doing that with the domain controller's own identity is a known weakness.

## Step 6. OUs, groups and users

**What.** An OU tree that separates users, groups, workstations, servers, service accounts and disabled users. 30 users created from a CSV with department, title and manager. Groups follow AGDLP.

**Why.** OUs are where Group Policy is linked and where administration is delegated, so the tree follows how the environment is managed. AGDLP means accounts go in global groups by role, global groups go in domain local groups by resource, and only domain local groups get permissions. A job change is then one group change and nobody edits folder permissions.

## Step 7. File server

**What.** FS01 joins the domain into the Servers OU and gets the File Server and File Server Resource Manager roles. Five shares, each with inheritance removed and permissions granted only to resource groups. Access based enumeration is on. Coaches have an explicit deny on Medical.

**Why.** There are two permission layers. Share permissions stay wide and NTFS permissions stay tight, and Windows applies the more restrictive of the two, so NTFS is the one place access is managed. The explicit deny is a separation of duties control. It holds even if someone adds a coach to a medical group by mistake, because deny is evaluated before allow.

## Step 8. Group Policy

**What.** Three GPOs. A firewall policy linked to the Workstations OU, a firewall policy linked to the Servers OU, and drive maps linked to the Users OU.

**Why.** The firewall policies are default deny inbound with a short allow list, limited to the domain profile and the lab subnet. A workstation accepts ping and Remote Desktop. A server also accepts SMB and WinRM. Logging records allowed and blocked connections. Drive maps use item level targeting on department groups, so one GPO serves every department and drive letters follow group membership.

## Step 9. Recovery

**What.** The AD Recycle Bin is enabled. DC01 gets a separate backup disk and a system state backup taken with Windows Server Backup.

**Why.** The two layers solve different problems. The Recycle Bin restores a deleted object in seconds with its attributes and group memberships intact. The system state backup holds the AD database, SYSVOL, the registry and boot files, which is what you need to rebuild a domain controller or do an authoritative restore. A second domain controller is availability, not backup, because a bad change replicates to both.

## Step 10. Client

**What.** CL01 joins the domain into the Workstations OU and applies the workstation firewall policy. Share access is then tested from the client as a coach and as a doctor.

**Why.** Testing from the client as real users exercises the whole path: DNS, the server firewall, Kerberos, the share permission and NTFS. The test includes the deny case. A coach signing in sees K: and T: only.

## Step 11. Health check

**What.** One script that checks VMs, replication, DNS on each server separately, DHCP, share access, Group Policy application, drive maps and recovery.

**Why.** Running it after any change tells me the state of the environment before I claim it works.

## Step 12. Remove the setup answer file

**What.** One script deletes the unattended setup answer file from every VM, checks every place Windows Setup keeps one, and reports pass or fail per VM.

**Why.** The answer file is only needed on first boot, and it can hold the admin password that setup used. Windows normally scrubs the password after setup, but I do not rely on that. The file is deleted and the deletion is verified.

## Latest result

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
