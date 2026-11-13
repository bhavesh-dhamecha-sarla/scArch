# scArch Installation & Admin Guide

This guide takes a Salesforce admin from an empty org to a scheduled archive job.

1. [Prerequisites](#1-prerequisites)
2. [Deploy](#2-deploy)
3. [Configure the server connection](#3-configure-the-server-connection)
4. [Assign permissions](#4-assign-permissions)
5. [Admin Center walkthrough](#5-admin-center-walkthrough)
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
| Tabs | scArch Admin Center, Archive Configurations |
| Permission sets | scArch Admin, scArch User |
| Named Credentials | scArch_API (v1), scArch_API_v2 |
| External Credential | scArch_Server |
| Objects | scArch Admin Config (protected custom setting), scArch Archive Configuration |

> The demo objects in `sample-data/` are not part of the app. Deploy them only to
> a sandbox or scratch org if you want test data:
> `sf project deploy start --source-dir sample-data`

## 3. Configure the server connection

All calls from Salesforce to the scArch server go through Named Credentials;
there are no hard-coded URLs in the code.

1. **Setup → Named Credentials → Named Credentials tab**
   - Edit **scArch API**: set URL to `https://<your-scarch-server>/api/v1`
   - Edit **scArch API v2**: set URL to `https://<your-scarch-server>/api/v2`
2. **Setup → Named Credentials → External Credentials tab → scArch Server**
   - Confirm the principal **scArch_Principal** exists. Add any authentication
     parameters your scArch server requires.
3. Leave *Named Credential* in the Admin Center **Webserver Setup** tab blank to use
   `scArch_API`, or enter another Named Credential name to override it.

## 4. Assign permissions

| Permission set | Give to | Grants |
|---|---|---|
| **scArch Admin** | Admins who set up and schedule archiving | scArch app and tabs, full access to Archive Configurations, the `scArch_Admin` custom permission, use of the scArch_Server credential |
| **scArch User** | Anyone who should see archived records | Read-only Archive Configurations, the `scArch_User` custom permission, use of the scArch_Server credential |

```bash
sf org assign permset -n scArch_Admin -o <alias> -b <username>
```

Users with **Modify All Data** pass the admin check even without the permission
set, so a System Administrator can complete setup immediately after install.
They still need a permission set to use the Named Credential for callouts.

## 5. Admin Center walkthrough

Open **App Launcher → scArch → scArch Admin Center**. Work through the tabs in order.

| # | Tab | What to do |
|---|---|---|
| 1 | **Registration Form** | Review the org details and register. The server returns a product key and the registration status becomes *Registered*. |
| 2 | **Subscription** | Enter a renewal key when your subscription is extended. |
| 3 | **Client Details** | Enter the client name, account ID and secret issued by scArch. Saved secrets are never shown again; leave the field blank to keep the current value. |
| 4 | **Webserver Setup** | Optional Named Credential override (see step 3 above). |
| 5 | **Database Setup** | Host, port, database name and user for the archive database. |
| 6 | **Salesforce Setup** | Login domain, username and password + security token of the integration user. The server uses these to read records. |
| 7 | **Object Details** | Choose an object, its fields, whether to include child records, and the date range / frequency. Saving creates an *Archive Configuration* and sends the job to the server. |
| 8 | **Quick Schedule** | Fast path: pick an object and date range and schedule it, with or without related objects. |
| 9 | **Scheduled Jobs** | List, edit or delete existing archive configurations. |

**How child objects are handled:** when you save a parent object, scArch
automatically creates child configurations for every child object that is
cascade-deleted with the parent (master-detail), so related records are archived
together.

**Where secrets are stored:** credentials entered in tabs 3, 5 and 6 are kept in
the *scArch Admin Config* protected custom setting. In the managed package these
values are not readable by subscriber admins or by code outside the package.

## 6. Schedule the nightly job

The nightly batch sends an archive job for every parent configuration and
updates its *Last Archive Date*. Schedule it once (runs at 02:00 org time):

```apex
ScArchArchiveScheduler.scheduleDaily();
```

Run it from **Developer Console → Execute Anonymous** as a user with the
scArch Admin permission set. Check it under **Setup → Scheduled Jobs**.

> Current limitation: every parent configuration is sent each night regardless of
> its *Archive Frequency* value.

## 7. Show archived data to users

The **scArch Archived Data** component (`scArchGenericDataTable`) shows archived
records in a paged table.

1. Edit any App, Home or Record page in Lightning App Builder.
2. Drag in **scArchGenericDataTable** and set:

| Property | Meaning | Default |
|---|---|---|
| Object Name | API name of an object that has an Archive Configuration | (blank, user picks) |
| Field Set API Name | Field set that controls the columns | configured fields |
| Date Range JSON | Optional fixed date filter | — |
| Sort JSON | Sort order | `[{"field":"Id","direction":"asc"}]` |
| Endpoint Path | Server read endpoint | `/archive/read/scArchQuery` |
| Page Size | Rows per page | 20 |
| Title | Card title | Archived Data |

Users need the **scArch User** (or Admin) permission set to load data.

## 8. Troubleshooting

| Symptom | Likely cause / fix |
|---|---|
| "You need the scArch Admin permission set…" | Assign **scArch Admin** to the user. |
| "You need the scArch User permission set…" | Assign **scArch User** to the viewer. |
| Callout fails with *Unauthorized endpoint* or no credential | Named Credential URL not set, or the user's permission set lacks access to the scArch_Server principal. |
| "Quick schedule request failed … (HTTP 401)" | Server token rejected: check Registered User ID / password and registration status. |
| "Object is not available for archiving" | The object isn't queryable for the running user, or the API name is wrong. |
| Archived table is empty | No Archive Configuration for that object yet, or the server hasn't completed the job. |
| Deploy error about `isNavAutomaticallySaved` | Older copy of `scArch.app-meta.xml`; remove that element. |
