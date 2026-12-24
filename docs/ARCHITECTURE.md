# scArch Architecture & Developer Guide

## 1. Overview

scArch is split into two systems:

- **Salesforce package (this repo)** — configuration UI, configuration storage,
  job submission (on save and nightly), and an archived-data viewer.
- **scArch server** — authenticates the org, receives job definitions, logs into
  Salesforce as the integration user, reads the records, writes them to the
  archive database, and serves archived data back on request.

Salesforce never sends record data in the main flow. It sends a **job
description** (object, fields, date range, child relationships) and the server
pulls the data.

**Deletion:** once a job's archive is complete, the scArch server (FastAPI)
deletes the archived records from Salesforce using the **Bulk API** as the
integration user. No deletion logic lives in this repo by design; records are
never deleted before the archive copy is confirmed.

## 2. Components

### Apex

| Class | Role |
|---|---|
| `AdminController` | Backend for the Admin Center. Schema discovery (objects, fields, child and lookup relationships), save/update/delete of configurations, registration, client-instance and subscription callouts. Submits archive jobs in `@future` methods after saves. |
| `ArchiveService` | Builds the archive job payload, obtains server tokens, sends create/update job requests. Also holds the legacy "query and send records" path and the dynamic-SOQL helpers. |
| `ArchiveBatch` | Batch over parent Archive Configurations; sends a job per configuration and stamps `Last_Archive_Date__c`. |
| `ArchiveScheduler` | Schedulable wrapper; `scheduleDaily()` registers the batch for 02:00. |
| `ArchiveConfigTriggerHandler` | On insert of a parent configuration, creates child configurations for each queryable cascade-delete child object. |
| `ArchivedDataController` | Backend for the archived-data table: object options, column metadata from field sets, paged read calls to the server. |
| `AccessControl` | Central permission checks (`requireAdmin`, `requireUser`). |

### Lightning Web Components

| Component | Role |
|---|---|
| `adminCenter` | Six-tab admin console (Registration, Subscription, Client Details, Object Details, Quick Schedule, Scheduled Jobs). Also exposed as the *scArch Admin Center* tab. |
| `fieldPicker` | Field selection used by Object Details. |
| `archiveObjectTable` | Scheduled-jobs list with edit/delete. |
| `archivedDataBrowser` | **Archived Data** tab: object picker (configured objects) above `archivedDataTable`. |
| `archivedDataTable` | Reusable paged table of archived records for App/Home/Record pages. |

### Trigger

`ArchiveConfigTrigger` (after insert on `Archive_Configuration__c`) → handler above.

## 3. Data model

### `Admin_Config__c` — protected hierarchy custom setting (one `Default` record)

| Field | Purpose |
|---|---|
| `Registration_Status__c`, `Product_Key__c`, `License_Key__c` | Registration and licensing |
| `Registered_User_Id__c`, `Registered_Password__c` | Credentials for `/auth/scArchToken` |
| `Client_Name__c`, `Client_ID__c`, `Client_Secret__c` | Client instance details (secret stored only in `Client_Secret__c`) |
| `DB_Host__c`, `DB_Port__c`, `DB_Name__c`, `DB_User__c` | Customer database details sent at registration, kept for reference. The password is sent to the server only and never stored. |
| `SF_Domain__c`, `SF_Username__c`, `SF_Token__c` | Integration user the server logs in as |
| `Frequency__c`, `Object_Name__c`, `Parent_Object__c`, `Is_Parent__c`, `Is_Child__c`, `Archive_Children__c` | Legacy per-object fields |


### `Archive_Configuration__c` — one record per archived object

| Field | Purpose |
|---|---|
| `Object_Name__c` | API name of the object |
| `Is_Parent__c`, `Parent_Object__c` | Parent/child structure |
| `Archive_Children__c`, `Has_Child_Records__c` | Include related children |
| `Master_Related_Objects__c`, `Lookup_Related_Objects__c` | JSON lists of related objects |
| `Field_Set_Name__c` | Columns for the viewer |
| `First_Archive_Date__c`, `Last_Archive_Date__c` | Date window / last run |
| `Archive_Frequency__c` | Picklist: `Daily` |
| `Status__c` | Picklist: `Active`, `Inactive` (not yet used by the batch) |
| `Has_Documents__c` | Reserved; currently always false |

## 4. Main flows

### Registration
`Registration Form` → `AdminController.registerOrg` → `POST callout:Server_API/init/scArchRegistration` → stores product key and status in the Admin Config.

Storage choice in the request body:

```json
// customer-managed database
{ "dataHosted": true,
  "archiveStorage": { "engine": "mssql", "host": "sql.customer.com", "port": 1433,
                      "database": "customer_archive", "authentication": "sql_password",
                      "username": "scarch_writer", "password": "<PASSWORD>" } }
// scArch-managed database
{ "dataHosted": false }
```

Registration with the customer's own database is sent to `callout:Server_API_v2/init/scArchRegistration` (`/api/v2`); scArch-hosted registration goes to `callout:Server_API/init/scArchRegistration` (`/api/v1`). All other calls use `Server_API`.

`AdminController.buildArchiveStorage` validates the details (all required; engine `mssql`; authentication `sql_password`; port 1–65535) before the callout.

### Schedule an object (Object Details / Quick Schedule)
1. Controller upserts `Archive_Configuration__c` (user mode).
2. Trigger creates child configurations for cascade-delete children.
3. `@future(callout=true)` → `ArchiveService`:
   - `POST callout:Server_API/auth/scArchToken` → bearer token
   - `POST callout:Server_API/archive/scArchCreateArchiveJob` (create) or `PUT …/archive/jobs/<id>` (update)

### Edit a schedule
Scheduled Jobs → Edit → `AdminController.updateArchiveConfiguration` saves the parent and child
configurations, then re-sends the parent's job with exactly the same request as Quick Schedule
(`POST callout:Server_API/archive/scArchCreateArchiveJob`, via `triggerArchiveJobsFuture`),
built from the saved object, frequency, dates, archive-children flag and related objects.
FastAPI/Odoo match the existing job by object name. Editing a child configuration re-sends its
parent's job.

### Nightly run
`ArchiveScheduler` → `ArchiveBatch` → one job per parent configuration → stamps `Last_Archive_Date__c`.

### View archived data
`archivedDataTable` → `ArchivedDataController.getPagedApiData` → `POST callout:Server_API/archive/read/scArchQuery` → rows + paging info.

## 5. Server API contract

| Method | Path (relative to Named Credential) | Purpose |
|---|---|---|
| POST | `/auth/scArchToken` | Exchange registered user ID/password for a bearer token |
| POST | `/init/scArchRegistration` | Register the org, returns product key |
| POST | `/init/scArchValidateKey` | Validate a subscription renewal key |
| POST | `/instances/scArchClientDetails` | Register the client instance |
| POST | `/archive/scArchCreateArchiveJob` | Create an archive job (v1 and v2) |
| PUT | `/archive/jobs/<id>` | Update an existing job |
| POST | `/archive/read/scArchQuery` | Paged read of archived records |

Create-job request (`/archive/scArchCreateArchiveJob`). Quick Schedule, Object Details,
Edit and the scheduled batch all send this one format, built by
`ArchiveService.buildDescribeDrivenArchiveJobPayload` (from a saved configuration via
`buildArchiveJobPayloadFromConfig`):

```json
{"orgId":"00D...","environment":"sandbox","objectName":"Account",
 "startDate":"2026-12-01","endDate":"2027-01-01","frequency":"Weekly",
 "correlationId":"sf-quick-Account-...","archiveChildren":false,
 "masterRelatedObjects":[],"lookupRelatedObjects":[]}
```

The server resolves fields and child relationships itself from the object name.
It answers HTTP 200 even when it rejects a request; `ArchiveService.isJobAccepted`
treats a job as accepted only when `code` is `"0"`, and rejections are logged at ERROR
with the server's code and message (Quick Schedule also shows the reason to the admin).

All requests send `Authorization: Bearer <token>` (except the token call) and
`X-Principal: scArch_Principal`.

## 6. Security model

| Concern | Implementation |
|---|---|
| Endpoints | Only via Named Credentials `Server_API` (`/api/v1`, all calls) and `Server_API_v2` (`/api/v2`, own-database registration only), authenticated through External Credential `Server` (principal `scArch_Principal`). No hard-coded hosts. |
| Who can configure | `AccessControl.requireAdmin()` on every admin `@AuraEnabled` method: `Admin` custom permission or Modify All Data. |
| Server path for reads | Fixed to `/archive/read/scArchQuery` in Apex; pages cannot change it, and only objects with an Archive Configuration can be read. |
| Who can view archives | `AccessControl.requireUser()`: `Viewer` or admin. |
| CRUD/FLS & sharing | Dynamic SOQL runs with `AccessLevel.USER_MODE`; configuration queries use `WITH USER_MODE`; configuration DML uses `as user`. Object and field names are validated against the schema before use in dynamic SOQL. |
| Secrets | Stored in a protected custom setting; never returned to the browser (UI receives only `hasClientSecret`); not written to debug logs. |
| Logs | **Temporary:** every server call goes through `ArchiveService.send`, which logs the request and response at INFO with passwords, tokens and secrets masked (`***`). Set `ArchiveService.logCallouts` to `false` (or remove the logging) before security review. |

## 7. Testing

```bash
sf apex run test --test-level RunLocalTests --code-coverage --result-format human --wait 10
npm test            # LWC Jest
```

| Test class | Covers |
|---|---|
| `ArchiveServiceTest` | Payloads, token/job callouts (HttpCalloutMock), admin config save/load |
| `AdminControllerTest` | Admin controller paths |
| `ArchiveConfigTriggerTest` | Child configuration creation |
| `ArchivedDataControllerTest` | Paged reads, column metadata |
| `AccessControlTest` | Admin pass / standard user blocked |

Callout tests match on endpoint fragments such as `/archive/scArchCreateArchiveJob`.

## 8. Naming

API names carry no product prefix; the namespace provides it. With namespace
`scarch`, `Admin_Config__c` installs as `scarch__Admin_Config__c` and the
`AdminController` class as `scarch.AdminController`. Labels shown to users keep
the "scArch" product name.

## 9. Packaging

- `sfdx-project.json` defines the 2GP package `scArch` over `force-app`;
  `sample-data` is a non-packaged directory.
- Before the first version: register a namespace and set `"namespace"`, then
  `sf package create --name scArch --package-type Managed --path force-app`.
- Apex is on API 66.0 (`WITH USER_MODE` requires 58+).

## 10. Salesforce access for the scArch server

The server signs in to each customer org with the OAuth 2.0 **client credentials flow**
through a **Local external client app the customer creates after install** (see the Admin
Guide). The external client app is not part of the package: packaging it failed with
`These entities are not supported: [ExtlClntAppOauthSecuritySettings]`.

`AdminController.registerInstance` (Client Details → Connect) sends `orgId`, `environment`,
`orgDomain`, `apiVersion`, `runtimeKey` (consumer key) and `runtimeToken` (consumer secret) to
`POST /api/v1/instances/scArchClientDetails`. The server uses the org domain and these
credentials to request tokens for the customer's Run As user.

## 11. Known gaps

- No job-run tracking object; failures only reach debug logs.
- Batch ignores `Archive_Frequency__c` and `Status__c`; one token + one job
  callout per configuration (callout limits at scale).
- Two job-submission paths (describe-driven v2 and legacy record push) — pick one.
- `Has_Documents__c` / file archiving not implemented; no restore.
