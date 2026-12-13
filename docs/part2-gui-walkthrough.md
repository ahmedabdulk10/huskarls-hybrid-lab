# Part 2: GUI walkthrough

After the scripts built the lab, I opened every console and checked the result by eye. This page shows what each console looks like, what it proves, and what I found along the way.

Everything here was captured on December 13, 2026.

## 1. Server Manager

The starting point on a Windows server. It shows the health of each installed role and lets me manage the other servers from one place over WinRM.

![Server Manager dashboard with four healthy roles](screenshots/01-server-manager-dashboard.png)

All four roles on DC01 are healthy: AD DS, DHCP, DNS, and File and Storage Services.

![All Servers showing three servers online](screenshots/02-server-manager-all-servers.png)

DC01, DC02 and FS01 are all managed from DC01. FS01 answers because the server firewall policy allows WinRM from the lab subnet.

**Found here:**

* A "promote this server" flag was still showing. The domain controllers were promoted with PowerShell, and Server Manager only clears that flag when its own wizard does the promotion. I confirmed the role with the replication checks and dismissed it.
* Three services showed as stopped. All three were per user services or an inventory task that stop by design. None belong to a server role, so I left the alert settings alone.
* DC02 showed "data retrieval failures". The task details gave the cause: its WinRM reply was 515 KB and the default limit is 500 KB. Raising `MaxEnvelopeSizekb` fixed it.

## 2. Active Directory Users and Computers

The day to day console for users, groups and computers.

![OU tree with the Coaching OU selected](screenshots/03-aduc-ou-tree.png)

The OU tree separates users, groups, workstations, servers, service accounts and disabled users. Coaching holds its seven users.

![Luis Ortega's organization tab](screenshots/04-aduc-user-organization.png)

Title, department, company and manager came from the CSV. The direct reports list fills in by itself, because another user's manager attribute points here.

![DL_Coaching_RW has GG_Coaching as its only member](screenshots/05-aduc-group-nesting.png)

AGDLP in one picture. The resource group contains a role group and no individual users.

## 3. Active Directory Sites and Services

The physical side of Active Directory: where the domain controllers are and how they replicate.

![Automatically generated replication connection from DC02](screenshots/06-sites-replication-connection.png)

The connection was built by the KCC, not by me. DC01 pulls changes from DC02, and DC02 has the mirror image.

![Global Catalog ticked on NTDS Settings](screenshots/07-sites-global-catalog.png)

Both domain controllers are global catalogs. The DNS alias on this window is the record a replication partner uses to find this server.

![Lab subnet mapped to the site](screenshots/08-sites-subnet.png)

I added the lab subnet and mapped it to the site. Clients use their subnet to find the nearest domain controller.

## 4. DNS Manager

Active Directory cannot work without DNS, so this is the first place I look when something in the domain misbehaves.

![Forward and reverse zones with the four host records](screenshots/09-dns-zones.png)

Both forward zones, the reverse zone, and a host record for every machine.

![The _msdcs zone](screenshots/09b-dns-msdcs-zone.png)

The zone that holds the domain controller locator records. This is the zone that was missing during the build.

![LDAP and Kerberos SRV records for both domain controllers](screenshots/10-dns-srv-records.png)

Clients find a domain controller by asking for these records. Both servers have equal priority and weight, so clients treat them as interchangeable.

![Zone properties showing AD integrated and secure only](screenshots/11-dns-zone-properties.png)

The zone is stored in Active Directory, replicates to every DNS server in the domain, and accepts secure updates only.

![Forwarders](screenshots/12-dns-forwarders.png)

Names the servers do not know go to two public resolvers, with root hints as the fallback.

## 5. DHCP

![Scope options](screenshots/13-dhcp-scope-options.png)

Every lease carries the gateway, both domain controllers as DNS servers, and the domain name. The green tick on IPv4 means the server is authorized in Active Directory.

![CL01 holding its reservation](screenshots/14-dhcp-address-leases.png)

The client holds its reserved address.

![DHCP DNS settings](screenshots/15-dhcp-dns-settings.png)

DHCP registers client records in DNS and removes them when a lease ends.

## 6. Group Policy Management

![Three GPOs linked to three OUs](screenshots/16-gpmc-tree-links.png)

Each policy is linked to the OU it manages. The department OUs under Users inherit the drive map policy.

![Four inbound rules in the server firewall policy](screenshots/17-gpmc-server-firewall-rules.png)

The server allow list: ping, SMB, Remote Desktop and WinRM, each limited to the lab subnet and the domain profile.

![Firewall on, inbound blocked, outbound allowed](screenshots/18-gpmc-firewall-profile.png)

Default deny inbound, set by policy so it cannot be switched off on the server.

![Five drive map items](screenshots/19-gpmc-drive-maps.png)

One policy holds all five drives. Each uses the Replace action.

![Item level targeting on GG_Coaching](screenshots/20-gpmc-item-level-targeting.png)

The K: drive maps only for members of the coaching group. The policy stores the group's SID, so renaming the group would not break it.

## 7. File server

![Five shares on FS01](screenshots/21-fs-shares.png)

![NTFS permissions on the Medical folder](screenshots/22-fs-ntfs-medical.png)

Five entries, all groups, no individual users. Inheritance is off. The one deny entry keeps coaches out.

![Effective access for a coach: everything denied](screenshots/23-fs-effective-access-coach.png)

![Effective access for a doctor: Modify](screenshots/24-fs-effective-access-doctor.png)

Windows calculates what each person can do from their group membership. The coach gets nothing. The doctor gets Modify. The four rights still denied to her are limited by the share permission, so nobody can change permissions or take ownership over the network.

![Soft quotas in File Server Resource Manager](screenshots/25-fs-fsrm-quotas.png)

Soft quotas report on usage and never block a save.

## 8. Recycle Bin demo

I deleted a real user and restored him.

![Isaac Warsame in Deleted Objects](screenshots/26-adac-deleted-objects.png)

Deleted. Active Directory recorded where he came from.

![Isaac Warsame back in the Scouting OU](screenshots/27-adac-user-restored.png)

![His group membership is intact](screenshots/27b-adac-restored-membership.png)

Restored to his original OU with his group membership, title and manager unchanged. Nobody added him back to the group.

![PowerShell history showing Remove-ADObject and Restore-ADObject](screenshots/28-adac-powershell-history.png)

The Administrative Center shows the cmdlet behind each click. Both restores used the same object GUID, so he came back as the same object and not a copy.

## 9. Windows Server Backup

![Successful system state backup](screenshots/29-wsb-backup-status.png)

![Recovery options](screenshots/30-wsb-recovery-type.png)

The backup can restore the system state, a whole volume, or individual files. I took the backup and opened the recovery wizard. I have not done a full system state restore in this lab.

## 10. Signing in as real users

Three people, one computer, one drive map policy.

![Coach sees K: and T:](screenshots/31-cl01-coach-drives.png)

Luis Ortega, Offensive Coordinator: Coaching and Team Shared.

![Coach is refused when he types the Medical path](screenshots/32-cl01-coach-blocked-medical.png)

He has no M: drive. When he types the path by hand, the permission still refuses him. The mapped drive is a convenience. The permission is the control.

![Doctor sees M: and T:](screenshots/33-cl01-doctor-drives.png)

![Doctor opens Medical and creates a file](screenshots/34-cl01-doctor-medical-open.png)

Rachel Stein, Head Team Physician: Medical and Team Shared. She can open the share and create a file.

![Front Office sees T: only](screenshots/35-cl01-frontoffice-drives.png)

Elena Vasquez, Executive Assistant: Front Office has no department share, so she gets Team Shared only.

## 11. Firewall test

Run from DC01. The full output is in [36-firewall-tests.txt](screenshots/36-firewall-tests.txt).

| Test | Result | Why |
|---|---|---|
| Ping CL01 | Replies | The workstation policy allows ping from the lab subnet |
| SMB to FS01 on port 445 | Succeeds | The server policy allows SMB |
| SMB to CL01 on port 445 | Fails | No workstation rule allows it |
| Firewall log on FS01 | Entries present | Logging is turned on by policy |

## Changes made by hand

Two settings were changed in the GUI or at a prompt during this walkthrough. A rebuild from the scripts would need these two lines as well.

```powershell
New-ADReplicationSubnet -Name '192.168.100.0/24' -Site 'Default-First-Site-Name'
Set-Item WSMan:\localhost\MaxEnvelopeSizekb -Value 8192    # on DC01 and DC02
```
