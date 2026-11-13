# scArch — Salesforce Data Archiving

scArch moves old, high-volume Salesforce records out of the org into an external
archive database, on a schedule, and lets users view the archived data again from
inside Salesforce. It frees data storage without losing access to history.

This repository is the **Salesforce side** of scArch: setup UI, configuration
objects, scheduling and the archived-data viewer. The **scArch server** (separate
codebase) performs the archive itself: it logs into the org with an integration
user, reads the records and stores them in the archive database.

```
Salesforce org (this repo)                         scArch server (external)
──────────────────────────                         ────────────────────────
Admin Center (LWC) ──► Configuration objects
        │                                           /auth/scArchToken
        ▼                                           /init/scArchRegistration
Apex controller / nightly batch ──archive job──►    /archive/scArchCreateArchiveJob
                                                    (pulls records via integration user,
                                                     writes them to the archive DB, then
                                                     deletes them from SF via Bulk API)
Archived Data table (LWC) ◄──paged results──        /archive/read/scArchQuery
```

## Documentation

| Guide | For |
|---|---|
| [Installation & Admin Guide](docs/ADMIN_GUIDE.md) | Deploying scArch, configuring credentials, registering the org, scheduling objects, giving users access |
| [Architecture & Developer Guide](docs/ARCHITECTURE.md) | How the code fits together, data model, server API contract, security model, testing |

## Repository layout

```
force-app/main/default/         Packaged scArch metadata
  applications/                 scArch Lightning app
  classes/                      Apex (controllers, service, batch, scheduler, security) + tests
  customPermissions/            scArch_Admin, scArch_User
  externalCredentials/          scArch_Server (identity for server callouts)
  lwc/                          scArchAdminCenter, scArchGenericDataTable,
                                scArchArchiveObjectTable, scArchFieldPicker
  namedCredentials/             scArch_API (v1), scArch_API_v2
  objects/                      scArch_Admin_Config__c, scArch_Archive_Configuration__c
  permissionsets/               scArch_Admin, scArch_User
  tabs/                         Admin Center, Archive Configurations
  triggers/                     ScArchArchiveConfigTrigger
sample-data/                    Demo objects (Payment_*, InContact_Call_Log__c) — NOT packaged
manifest/package.xml            Full deploy manifest
config/                         Scratch org definition
```

## Quick start (developers)

Prerequisites: Salesforce CLI (`sf`), Node.js 18+, a Dev Hub.

```bash
npm install
sf org create scratch -f config/project-scratch-def.json -a scarch-dev -d
sf project deploy start --source-dir force-app
sf project deploy start --source-dir sample-data        # optional demo objects
sf org assign permset -n scArch_Admin
sf apex run test --test-level RunLocalTests --wait 10
sf org open --path lightning/n/scArch_Admin_Center
```

Then follow [Admin Guide → Configure](docs/ADMIN_GUIDE.md#3-configure-the-server-connection)
to point the Named Credentials at your scArch server.

Linting and formatting: `npm run lint`, `npm run prettier`, LWC tests: `npm test`.
Husky runs Prettier and ESLint on staged files before each commit.

## Status

Pre-release. Open items before the first managed-package version:

- Register a namespace and set it in `sfdx-project.json`
- Set the production server URL on the `scArch_API` / `scArch_API_v2` Named Credentials
- Job run tracking, per-object frequency handling, failure notifications
- Apex test coverage ≥ 85% and LWC Jest tests
