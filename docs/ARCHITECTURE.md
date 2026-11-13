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
| `ScArchAdminController` | Backend for the Admin Center. Schema discovery (objects, fields, child and lookup relationships), save/update/delete of configurations, registration, client-instance and subscription callouts. Submits archive jobs in `@future` methods after saves. |
| `ScArchArchiveService` | Builds the archive job payload, obtains server tokens, sends create/update job requests. Also holds the legacy "query and send records" path and the dynamic-SOQL helpers. |
| `ScArchArchiveBatch` | Batch over parent Archive Configurations; sends a job per configuration and stamps `Last_Archive_Date__c`. |
| `ScArchArchiveScheduler` | Schedulable wrapper; `scheduleDaily()` registers the batch for 02:00. |
| `ScArchArchiveConfigTriggerHandler` | On insert of a parent configuration, creates child configurations for each queryable cascade-delete child object. |
| `ScArchGenericDataTableController` | Backend for the archived-data table: object options, column metadata from field sets, paged read calls to the server. |
| `ScArchSecurity` | Central permission checks (`requireAdmin`, `requireUser`). |

### Lightning Web Components

| Component | Role |
|---|---|
| `scArchAdminCenter` | Nine-tab admin console (registration → scheduled jobs). Also exposed as the *scArch Admin Center* tab. |
| `scArchFieldPicker` | Field selection used by Object Details. |
| `scArchArchiveObjectTable` | Scheduled-jobs list with edit/delete. |
| `scArchGenericDataTable` | Reusable paged table of archived records for App/Home/Record pages. |

### Trigger

`ScArchArchiveConfigTrigger` (after insert on `scArch_Archive_Configuration__c`) → handler above.

## 3. Data model

### `scArch_Admin_Config__c` — protected hierarchy custom setting (one `Default` record)

| Field | Purpose |
|---|---|
| `Registration_Status__c`, `Product_Key__c`, `License_Key__c` | Registration and licensing |
| `Registered_User_Id__c`, `Registered_Password__c` | Credentials for `/auth/scArchToken` |
| `Client_Name__c`, `Client_ID__c`, `Client_Secret__c` | Client instance details |
| `Named_Credential__c` | Optional override; blank → `scArch_API` |
| `DB_Host__c`, `DB_Port__c`, `DB_Name__c`, `DB_User__c`, `DB_Password__c` | Archive database connection |
| `SF_Domain__c`, `SF_Username__c`, `SF_Token__c` | Integration user the server logs in as |
| `Frequency__c`, `Object_Name__c`, `Parent_Object__c`, `Is_Parent__c`, `Is_Child__c`, `Archive_Children__c` | Legacy per-object fields |

> Note: the Admin Center's *Client Secret* input is currently persisted to
> `DB_Password__c`. Consider moving it to `Client_Secret__c`.

### `scArch_Archive_Configuration__c` — one record per archived object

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
`Registration Form` → `ScArchAdminController.registerOrg` → `POST callout:scArch_API/init/scArchRegistration` → stores product key and status in the Admin Config.

### Schedule an object (Object Details / Quick Schedule)
1. Controller upserts `scArch_Archive_Configuration__c` (user mode).
2. Trigger creates child configurations for cascade-delete children.
3. `@future(callout=true)` → `ScArchArchiveService`:
   - `POST callout:scArch_API/auth/scArchToken` → bearer token
   - `POST callout:scArch_API_v2/archive/scArchCreateArchiveJob` (create) or `PUT …/archive/jobs/<id>` (update)

### Nightly run
`ScArchArchiveScheduler` → `ScArchArchiveBatch` → one job per parent configuration → stamps `Last_Archive_Date__c`.

### View archived data
`scArchGenericDataTable` → `ScArchGenericDataTableController.getPagedApiData` → `POST callout:scArch_API/archive/read/scArchQuery` → rows + paging info.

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

Archive job payload keys: `orgId`, `environment` (production/sandbox),
`objectName`, `fields`, `dateField`, `startDate`, `endDate`, `firstArchiveDate`,
`previousArchiveDate`, `archiveRunAt`, `frequency`, `archiveChildren`,
`childObjects`, `childRelationships`, `masterRelatedObjects`,
`lookupRelatedObjects`, `hasDocuments`, `externalStorageEnabled`,
`correlationId` (plus `records` on the legacy push path).
`Id` and `CreatedDate` are always included in `fields`.

All requests send `Authorization: Bearer <token>` (except the token call) and
`X-Principal: scArch_Principal`.

## 6. Security model

| Concern | Implementation |
|---|---|
| Endpoints | Only via Named Credentials `scArch_API` / `scArch_API_v2`, authenticated through External Credential `scArch_Server` (principal `scArch_Principal`). No hard-coded hosts. |
| Who can configure | `ScArchSecurity.requireAdmin()` on every admin `@AuraEnabled` method: `scArch_Admin` custom permission or Modify All Data. |
| Who can view archives | `ScArchSecurity.requireUser()`: `scArch_User` or admin. |
| CRUD/FLS & sharing | Dynamic SOQL runs with `AccessLevel.USER_MODE`; configuration queries use `WITH USER_MODE`; configuration DML uses `as user`. Object and field names are validated against the schema before use in dynamic SOQL. |
| Secrets | Stored in a protected custom setting; never returned to the browser (UI receives only `hasClientSecret`); not written to debug logs. |
| Logs | No request/response bodies, tokens or endpoints in `System.debug`. |

## 7. Testing

```bash
sf apex run test --test-level RunLocalTests --code-coverage --result-format human --wait 10
npm test            # LWC Jest
```

| Test class | Covers |
|---|---|
| `ScArchArchiveServiceTest` | Payloads, token/job callouts (HttpCalloutMock), admin config save/load |
| `ScArchAdminControllerTest` | Admin controller paths |
| `ScArchArchiveConfigTriggerTest` | Child configuration creation |
| `ScArchGenericDataTableControllerTest` | Paged reads, column metadata |
| `ScArchSecurityTest` | Admin pass / standard user blocked |

Callout tests match on endpoint fragments such as `scArch_API_v2/archive/scArchCreateArchiveJob`.

## 8. Packaging

- `sfdx-project.json` defines the 2GP package `scArch` over `force-app`;
  `sample-data` is a non-packaged directory.
- Before the first version: register a namespace and set `"namespace"`, then
  `sf package create --name scArch --package-type Managed --path force-app`.
- Apex is on API 66.0 (`WITH USER_MODE` requires 58+).

## 9. Known gaps

- No job-run tracking object; failures only reach debug logs.
- Batch ignores `Archive_Frequency__c` and `Status__c`; one token + one job
  callout per configuration (callout limits at scale).
- Two job-submission paths (describe-driven v2 and legacy record push) — pick one.
- `Has_Documents__c` / file archiving not implemented; no restore.
