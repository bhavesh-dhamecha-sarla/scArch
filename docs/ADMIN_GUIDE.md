# scArch Installation & Admin Guide

This guide takes a Salesforce admin from an empty org to a scheduled archive job.

1. [Prerequisites](#1-prerequisites)
2. [Deploy](#2-deploy)
3. [Configure the server connection](#3-configure-the-server-connection)
4. [Assign permissions](#4-assign-permissions)
5. [Admin Center walkthrough](#5-admin-center-walkthrough)
   - [Connect scArch to this org (external client app)](#connect-scarch-to-this-org-external-client-app)
6. [Schedule the nightly job](#6-schedule-the-nightly-job)
7. [Show archived data to users](#7-show-archived-data-to-users)
8. [Troubleshooting](#8-troubleshooting)

---

## 1. Prerequisites

- System Administrator access to the target org
- The scArch server URL and the credentials issued to you (user ID / password,
  client account ID / secret)
- A dedicated **integration user** in the org that the scArch server will use to
  read records. It needs read access to every object you plan to archive.
- Salesforce CLI if deploying from source

## 2. Deploy

**From source (whole app):**

```bash
sf project deploy start --manifest manifest/package.xml --target-org <alias> --test-level RunLocalTests
```

**Managed package:** install the package link provided by the scArch team
(once published) and choose *Install for Admins Only*.

What gets installed:

| Component | Name |
|---|---|
| Lightning app | scArch |
| Tabs | scArch Admin Center, Archived Data, Archive Configurations |
| Permission sets | scArch Admin, scArch User |
| Named Credentials | Server_API (all calls), Server_API_v2 (registration with your own database only) |
| External client app | **Not included** – you create it after install (see *Connect scArch to this org*) |
| External Credential | Server |
| Objects | scArch Admin Config (protected custom setting), scArch Archive Configuration |

> The demo objects in `sample-data/` are not part of the app. Deploy them only to
> a sandbox or scratch org if you want test data:
> `sf project deploy start --source-dir sample-data`

## 3. Configure the server connection

All calls from Salesforce to the scArch server go through Named Credentials;
there are no hard-coded URLs in the code.

1. **Setup → Named Credentials → Named Credentials tab**
   - **scArch API** (`Server_API`) points at the scArch server, e.g. `https://<your-scarch-server>/api/v1`.
   - **scArch API v2 (customer database)** (`Server_API_v2`) points at the same server's `/api/v2`. It is used only to register with your own SQL Server database.
   - Change these only if scArch support asks you to.
2. **Setup → Named Credentials → External Credentials tab → scArch Server**
   - Confirm the principal **scArch_Principal** exists. Add any authentication
     parameters your scArch server requires.

## 4. Assign permissions

| Permission set | Give to | Grants |
|---|---|---|
| **scArch Admin** | Admins who set up and schedule archiving | scArch app and tabs, full access to Archive Configurations, the `Admin` custom permission, use of the Server credential |
| **scArch User** | Anyone who should see archived records | Read-only Archive Configurations, the `Viewer` custom permission, use of the Server credential |

```bash
sf org assign permset -n Admin -o <alias> -b <username>
```

Users with **Modify All Data** pass the admin check even without the permission
set, so a System Administrator can complete setup immediately after install.
They still need a permission set to use the Named Credential for callouts.

## 5. Admin Center walkthrough

Open **App Launcher → scArch → scArch Admin Center**. Work through the tabs in order.

| # | Tab | What to do |
|---|---|---|
| 1 | **Registration Form** | Review the org details, choose **where archived data is stored**, and register. The server returns a product key and the status becomes *Registered*. See [Choosing where data is stored](#choosing-where-data-is-stored). |
| 2 | **Subscription** | Enter a renewal key when your subscription is extended. |
| 3 | **Client Details** | Enter the client name, account ID and secret issued by scArch. Saved secrets are never shown again; leave the field blank to keep the current value. |
| 6 | **Salesforce Setup** | Login domain, username and password + security token of the integration user. The server uses these to read records. |
| 7 | **Object Details** | Choose an object, its fields, whether to include child records, and the date range / frequency. Saving creates an *Archive Configuration* and sends the job to the server. |
| 8 | **Quick Schedule** | Fast path: pick an object and date range and schedule it, with or without related objects. |
| 9 | **Scheduled Jobs** | List, edit or delete existing archive configurations. |

### Connect scArch to this org (external client app)

The scArch server reads the records to archive and deletes them after archiving
(Bulk API). It signs in to your org with the **OAuth 2.0 client credentials flow**
through an external client app that you create once, after installing scArch.

**1. Create an integration user**

- A dedicated user, e.g. *scArch Integration User*, with the **API Only User** permission.
- **Read** and **Delete** access to every object you plan to archive, including child objects.

**2. Create the external client app**

1. Setup → **External Client App Manager** → **New External Client App**.
2. Name `scArch Integration`, your contact email, **Distribution State: Local**.
3. **Enable OAuth**:
   - Callback URL: `https://<your-scarch-server>/callback` (required by the form; not used by this flow).
   - Selected OAuth scopes: **Manage user data via APIs (api)**.
   - **Flow Enablement → Enable Client Credentials Flow** (accept the warning).
4. **Create**.

**3. Set the Run As user**

1. Open the app → **Policies** tab → **Edit**.
2. **OAuth Policies → OAuth Flows and External Client App Enhancements → Enable Client Credentials Flow**.
3. **Run As (Username)**: the integration user from step 1.
4. **Save**.

**4. Connect**

1. In the app, **Settings** tab → **OAuth Settings** → **Consumer Key and Secret** (Salesforce may
   email you a verification code).
2. In the scArch Admin Center, **Client Details** tab: paste the **Consumer Key** and
   **Consumer Secret**, then click **Connect**.

The secret is sent to the scArch server once over HTTPS and kept in a protected setting in
Salesforce; it is never shown again. To rotate it, generate a new secret on the app and
connect again.

> scArch uses the client credentials flow, not the username-password flow, which Salesforce
> retires on 20 February 2027.

### Choosing where data is stored

On the Registration Form, pick one option:

| Option | What happens |
|---|---|
| **scArch-managed database** | scArch stores the archive. Nothing else to fill in. |
| **My company's own database (SQL Server)** | Enter host, port (default 1433), database name, username and password of a SQL Server login that can write to that database. The scArch server must be able to reach the host. |

The database password is sent to the scArch server once, during registration, and is **not stored in Salesforce**. Host, port, database and username are kept for reference. To change the database or its password later, contact scArch support.

**How child objects are handled:** when you save a parent object, scArch
automatically creates child configurations for every child object that is
cascade-deleted with the parent (master-detail), so related records are archived
together.

**Where secrets are stored:** the client secret entered in tab 3 is kept in
the *scArch Admin Config* protected custom setting. In the managed package these
values are not readable by subscriber admins or by code outside the package.

## 6. Schedule the nightly job

The nightly batch sends an archive job for every parent configuration and
updates its *Last Archive Date*. Schedule it once (runs at 02:00 org time):

```apex
ArchiveScheduler.scheduleDaily();
```

Run it from **Developer Console → Execute Anonymous** as a user with the
scArch Admin permission set. Check it under **Setup → Scheduled Jobs**.

> Current limitation: every parent configuration is sent each night regardless of
> its *Archive Frequency* value.

## 7. Show archived data to users

**Archived Data tab (no setup needed).** The scArch app includes an **Archived Data** tab.
Users pick an archived object from the list and see its archived records. Only objects that
have an Archive Configuration are listed. The tab is visible to users with the **scArch
Admin** or **scArch Viewer** permission set.

**On your own pages (optional).** To show archived records on a record, app or home page,
edit the page in Lightning App Builder and add **archivedDataTable** (under *Custom –
Managed*):

| Property | Meaning | Default |
|---|---|---|
| Object Name | API name of an object that has an Archive Configuration | (blank) |
| Field Set API Name | Field set that controls the columns | configured fields |
| Date Range JSON | Optional fixed date filter | — |
| Sort JSON | Sort order | `[{"field":"Id","direction":"asc"}]` |
| Page Size | Rows per page | 20 |
| Title | Card title | Archived Data |

The **scArch Archived Data** component (the same object picker as the tab) can also be
added to app and home pages.

## 8. Troubleshooting

| Symptom | Likely cause / fix |
|---|---|
| "You need the scArch Admin permission set…" | Assign **scArch Admin** to the user. |
| "You need the scArch User permission set…" | Assign **scArch User** to the viewer. |
| Callout fails with *Unauthorized endpoint* or no credential | Named Credential URL not set, or the user's permission set lacks access to the Server principal. |
| "Quick schedule request failed … (HTTP 401)" | Server token rejected: check Registered User ID / password and registration status. |
| "Object is not available for archiving" | The object isn't queryable for the running user, or the API name is wrong. |
| "No archive is configured for …" | Create an Archive Configuration for that object first. |
| Archived table is empty | No Archive Configuration for that object yet, or the server hasn't completed the job. |
| Deploy error about `isNavAutomaticallySaved` | Older copy of `scArch.app-meta.xml`; remove that element. |
