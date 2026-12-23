# scArch Integration – External Client App policies (not packaged)

Salesforce does not allow External Client App **policies** in a managed package:
each customer org controls them itself after installing scArch.

These files record the policy settings used for development. To apply them to a
scratch org or sandbox:

```bash
sf project deploy start --source-dir eca-policies --target-org <alias>
```

Customers set the same things in Setup → External Client App Manager →
scArch Integration → Policies → Edit:

- **Enable Client Credentials Flow** – on
- **Run As** – the org's scArch integration user (API Only, read and delete access
  to the archived objects)
