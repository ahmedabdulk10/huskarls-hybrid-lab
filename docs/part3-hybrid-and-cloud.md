# Part 3: Hybrid identity and the cloud

Parts 1 and 2 built the Huskarls a team facility: a private network, a directory of 30 staff, file shares and the rules that protect them. All of it lives on servers inside the building.

Part 3 takes the team on the road. Staff now need the same identity outside the building, in Microsoft's cloud, without a second username or a second password. This page shows how the on prem directory was connected to Microsoft Entra ID, step by step, with what each screenshot proves.

This part is done in the admin consoles on purpose. Cloud identity is where I want to be able to explain every click.

**Status:** sections 1 to 10 are complete. Section 11 (license and sign in methods) is started. Conditional Access, PIM, password reset with writeback, Okta and Azure are still to come.

Captured between December 13 and December 28, 2026.

## The short version

| Before Part 3 | After |
|---|---|
| 30 staff exist only in Active Directory | The same 30 staff exist in Entra ID, kept in step every 30 minutes |
| A password works only inside the building | The same password works in the cloud, and a change on prem reaches the cloud in minutes |
| The staff PC is known only to the domain | The PC is known to both the domain and Entra ID (hybrid joined) |
| Department groups exist only on prem | The same groups are in the cloud, ready to drive access rules |

## Choices I made and why

| Choice | Why |
|---|---|
| Password hash sync, not pass through authentication | Cloud sign in keeps working if the building loses power or internet, and it allows leaked credential detection |
| Sync runs on the file server, not a domain controller | Domain controllers should run as little extra software as possible. In production the sync service gets its own server (see the note in section 6) |
| Only two OUs sync at first: staff and workstations | Admin accounts, service accounts, servers and disabled users have no business in the cloud |
| Admin accounts are cloud only, on the onmicrosoft domain | A problem on prem or with the custom domain cannot take the admins down with it |
| The sync was installed with a Hybrid Identity Administrator, not a Global Administrator | It is still a privileged role, but far narrower than Global Administrator, and it is the least privileged role the install accepts |
| Two emergency accounts, excluded from every access rule | If a rule or an outage locks everyone out, there is still a way in |

**The tradeoff of password hash sync.** Passwords reach the cloud in about two minutes, but other changes ride the 30 minute directory sync. An account disabled on prem can stay usable in the cloud for up to 30 minutes. The leaver process closes that gap by forcing a sync and revoking the user's cloud sessions.

## 1. The tenant

A tenant is a company's own private space in Microsoft Entra ID. Every user, group, device and rule in the cloud lives inside it.

![Tenant overview for NorthVillage Huskarls](screenshots/37-entra-tenant-overview.png)

The tenant is named NorthVillage Huskarls and starts on the free license. Security defaults are on at this point, which forces multifactor authentication for administrators until proper rules replace it.

## 2. Emergency accounts

Before building any access rule, I created two "break glass" accounts. They are Global Administrators that exist only in the cloud, are never used day to day, and will be excluded from every Conditional Access policy.

![Group that holds the two emergency accounts](screenshots/38-entra-breakglass-group.png)

Both accounts sit in one group, so every future rule can exclude the group once instead of naming accounts.

![Global Administrator assigned directly and permanently](screenshots/39-entra-breakglass-role.png)

The role is assigned directly and permanently. Emergency access must not depend on an approval step that could itself be broken.

![Microsoft Authenticator registered on an emergency account](screenshots/40-entra-breakglass-mfa.png)

Each account has a 32 character random password, stored encrypted outside this repo, plus Microsoft Authenticator.

**Honest note:** Microsoft recommends a FIDO2 security key per emergency account, because it resists phishing. This lab uses Authenticator. In production I would buy two keys and lock them in two different places.

## 3. Proving the domain is ours

Entra ID will not let a tenant use a domain name until the owner proves control of it. The proof is a TXT record, a short piece of text published in the domain's public DNS, that only the owner can create.

![TXT record at the DNS host](screenshots/41-cloudflare-txt-record.png)

The record sits at the root of `huskarls.football` at the DNS host.

![Domain shows as verified in Entra](screenshots/42-entra-domain-verified.png)

Microsoft looked the record up, matched the value and marked the domain Verified. Staff can now sign in as `name@huskarls.football` instead of a long Microsoft address.

## 4. Matching sign in names

**Script:** [`13-Set-LabUpnSuffix.ps1`](../scripts/13-Set-LabUpnSuffix.ps1)

A UPN (user principal name) is the email style sign in name, `user@domain`. The forest is called `ad.huskarls.football`, which is not a name Entra has verified. Synced as they were, all 30 users would have landed in the cloud with the fallback Microsoft address.

![UPN suffix added to the forest](screenshots/43-ad-upn-suffix.png)

`huskarls.football` is added as an alternative UPN suffix. The domain itself is not renamed.

![A user's account tab after the change](screenshots/44-aduc-user-upn.png)

Luis Ortega now signs in as `lortega@huskarls.football`. The older style name underneath, `HUSKARLS\lortega`, is untouched, so nothing on prem changed for him.

The script checks its own work: the suffix exists, 30 accounts use it, none are left on the old one.

## 5. An account made for the install

The sync wizard needs a work account in the tenant with enough rights to switch sync on. I created one for that job and gave it only the role the job needs.

![Signed in as the sync admin, with Entra Connect still disabled](screenshots/45-entra-syncadmin-signed-in.png)

This is the "before" picture: four users in the tenant and Microsoft Entra Connect shown as Disabled.

![Hybrid Identity Administrator role on the sync admin](screenshots/46-entra-syncadmin-role.png)

The role is Hybrid Identity Administrator. It is still a privileged role, but it is far narrower than Global Administrator and it is the least privileged role the install accepts.

## 6. Installing Entra Connect Sync

Entra Connect Sync is the service that copies users, groups and devices from Active Directory to Entra ID and keeps them in step. It was installed on FS01 with the custom path, because the express path syncs the whole domain.

![UPN suffixes checked against verified domains](screenshots/47-connect-signin-config.png)

The payoff of sections 3 and 4. The wizard compares the sign in names in AD to the domains Entra has verified. `huskarls.football` matches. The internal name is "Not Added", which is expected, since only admin and service accounts still use it and they do not sync.

![Only the staff and workstation OUs are selected](screenshots/48-connect-ou-filtering.png)

Sync is limited to two OUs. Everything else stays on prem.

![Summary of what the wizard will configure](screenshots/49-connect-ready-to-configure.png)

The summary lists the choices in one place: password hash synchronization, password writeback, and a safety limit that stops a sync from deleting more than 500 objects by accident. Password writeback is only enabled at this point. It is tested with self service password reset in section 11.

![Configuration complete](screenshots/50-connect-configuration-complete.png)

Configuration succeeded and the first sync started. The blue line names the source anchor: `mS-DS-ConsistencyGuid`. That attribute permanently ties each AD user to its cloud copy, so a rename or a move between OUs never breaks the link.

**Found here:**

* The first attempt stopped with "Invalid Credentials" on the directory page. My admin password was correct. The wizard had created its service account on one domain controller and then tried to sign in with it on the other, before replication copied it across. I forced replication, confirmed the account existed on both, and ran the wizard again.

  ![The error from the first attempt](screenshots/47b-connect-directory-error.png)

* The wizard recommends a TPM on the sync server to protect its keys. That is a hardening step I noted and did not act on in the lab.

**Honest note:** the sync server can read the password hashes of every synced user, so it is as sensitive as a domain controller. This lab runs it on the file server to save a machine. In production the sync service gets its own dedicated server, managed with the same care as a domain controller.

## 7. The first sync

![34 users in Entra, 30 of them synced from AD](screenshots/51-entra-synced-users.png)

34 users. The 30 staff show their `@huskarls.football` names with "On premises sync enabled: Yes". The four cloud only accounts show No. The staff now exist in both directories, and AD remains the place where they are managed.

## 8. One password, two places

Password hash sync never sends the password itself. The hash that AD stores is salted and hashed again many times before it leaves the building, so the original hash never reaches Microsoft. To prove it works end to end I ran a simple test with one user. Each step is followed by its screenshot.

**Step 1.** Luis signs in to Microsoft with a password that was only ever set in Active Directory. It is accepted, and Microsoft moves on to asking for a second factor.

![Cloud sign in accepted with the on prem password](screenshots/52-entra-cloud-signin-ad-password.png)

**Step 2.** I reset his password in Active Directory, on a domain controller, and changed nothing in the cloud:

```powershell
Set-ADAccountPassword lortega -Reset -NewPassword $newPassword
```

Three minutes later the old password is refused in the cloud.

![The old password is refused](screenshots/53-entra-old-password-rejected.png)

**Step 3.** The new password is accepted. Password changes sync on their own two minute cycle, separate from the 30 minute directory sync.

![The new password is accepted](screenshots/54-entra-new-password-accepted.png)

## 9. Hybrid join

A hybrid joined PC is known to both directories at once: the on prem domain and Entra ID. That gives the device its own identity in the cloud, which access rules can check.

![Service connection point configured for the forest](screenshots/55-connect-scp-configuration.png)

The wizard writes one small object into AD called a service connection point. It holds the tenant's ID and name. Every domain joined PC looks for it at startup and learns which tenant to register with.

![Hybrid join configuration complete](screenshots/56-connect-hybrid-join-complete.png)

The directory side is ready. The PC does the rest by itself: it creates a certificate, publishes it on its own computer object, the next sync carries that object to Entra, and the join completes.

![dsregcmd device state on CL01](screenshots/57-cl01-dsregcmd-status.png)

`dsregcmd /status` on the staff PC. `AzureAdJoined : YES` and `DomainJoined : YES` together mean hybrid joined. `TpmProtected : YES` means the device's key lives in the virtual TPM and cannot be copied off the machine.

![dsregcmd single sign on state](screenshots/58-cl01-dsregcmd-sso-prt.png)

`AzureAdPrt : YES`. Elena Vasquez signed in with her normal domain password and Windows quietly collected a Primary Refresh Token from Entra. That token is what signs her in to cloud apps without another prompt, and it is what a device based access rule will check.

![CL01 listed as hybrid joined in Entra](screenshots/59-entra-devices-hybrid-joined.png)

The cloud agrees. CL01 is listed as Microsoft Entra hybrid joined with a registration date, not "Pending".

**Found here:** FS01 also appears, as "Microsoft Entra registered" with the sync admin as owner. That happened when I signed in as the sync admin inside the wizard on that server. It is a side effect, not a hybrid join, and it is harmless.

## 10. Department groups in the cloud

**Script:** [`14-New-LabAllStaffGroup.ps1`](../scripts/14-New-LabAllStaffGroup.ps1)

The access rules, the Okta connection and the Azure permissions that come next all need to answer "who is this person". On prem that answer is already in the department groups, so I synced them instead of rebuilding them by hand in the cloud.

![The Groups OU added to the sync](screenshots/62-connect-ou-filtering-groups.png)

One more OU is ticked. I also added an all staff group with the 30 users as direct members, because app assignment in the cloud does not read groups nested inside groups.

![17 groups in Entra, 16 of them from AD](screenshots/63-entra-synced-groups.png)

The six `GG_` groups (who people are) and ten `DL_` groups (what a file share allows) arrive with the source "Windows Server AD". Only the `GG_` groups matter in the cloud. The `DL_` groups describe folder permissions on the file server and mean nothing to Entra.

**Known next step:** move the `DL_` groups into their own sub OU and leave that OU out of the sync, so the cloud holds only the groups it uses. The group count in Entra should drop from 17 to 7.

## 11. License and sign in methods (in progress)

The next features need a paid license. Conditional Access and password writeback need Entra ID P1. PIM needs P2. I started a one month P2 trial, which covers all three.

![Entra ID P2 trial with 100 licenses](screenshots/60-entra-p2-trial.png)

![Authentication methods policy](screenshots/61-entra-auth-methods-policy.png)

The authentication methods policy decides which second factors staff may use. Passkeys, Microsoft Authenticator and Temporary Access Pass are on. SMS and voice calls are off, because both can be intercepted. Authenticator prompts show the app name and the location of the sign in, and require the user to type a matching number, which defeats the trick of spamming someone with prompts until they tap approve.

## What comes next

* Conditional Access policies, tested in report only mode before they are switched on
* Privileged Identity Management, so admin roles are requested when needed instead of held all the time
* Self service password reset that writes the new password back to Active Directory
* Okta as a second identity platform, fed from Entra
* A small Azure virtual machine that staff sign in to with their Entra identity
* The joiner, mover, leaver demo across every system at once
