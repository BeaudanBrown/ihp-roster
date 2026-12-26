# Xero Live Suite

Runs Bepis's own Xero client against the Xero AU demo company, to catch what the
vendored API description and offline fakes cannot. Run it before a release that
changes Xero code, and after a demo company reset.

## Safety

- Refuses CI, and any organisation Xero does not report as an Australian demo
  company.
- Uses its own login file, separate from Bepis's connections. The login can also
  create pay runs and read payslips; production permissions do not change.
- Changes only people with the surname `Livesuite` and calendars named
  `Bepis Live`. It also fills in missing allowance types and creates Bepis's
  missing standard pay items.
- Posts its own old draft pay runs and opens the next pay period, on its own
  calendars only. Each run uses two weeks and one fortnight. Posted pay runs stay
  until the demo company is reset.
- `run` approves shifts in a database created for that run and dropped after.

## Use

Needs the four Xero development credentials described in the root README.

```bash
xero-live-suite login   # browser approval; needs port 7999
xero-live-suite check   # read only: what setup is missing
xero-live-suite seed    # create or repair the test data
xero-live-suite run     # seed, then every scenario
```

Choose only the demo company when approving. The login is saved to
`~/.local/state/bepis/xero-live-login.json`; set `XERO_LIVE_LOGIN_FILE` to use
another path. Never put it in a repository or synced folder.

A first seed took about 100 requests and four minutes. Requests are spaced to
stay under Xero's limit of 60 a minute.

## After a demo company reset

A reset disconnects the Xero app, gives the company and its records new IDs, and
leaves payroll off. Three steps need a person:

1. In My Xero, reset the demo company and check it is still the Australian one.
2. In that company, open **Payroll > Employees** once. Until then Xero answers
   "Payroll has not been provisioned".
3. Run `xero-live-suite login` and approve only the demo company.

Then `xero-live-suite run` rebuilds everything else. Bepis connections to the old
company stop working and must be reconnected and remapped.

## Starting state

Xero's API cannot delete employees, pay runs, calendars or pay items, so only a
demo company reset gives an empty company. Between resets:

- Each scenario that changes an employee first restores that employee: details,
  ordinary rate and exact pay template lines. Nothing relies on cleanup after a
  scenario, which a crash would skip.
- Every payslip check uses a pay run created for it. A draft keeps the pay
  templates it was created from, so an old one is never reused.
- Scenario 4 corrects the timesheet from scenario 3 and needs it to pass first.
- `check` and `run` list employees, calendars and earnings pay items that are
  neither demo data nor the suite's. They are ignored, never changed.

If Xero refuses to post an old draft, open it in Xero, fix or delete it, and run
again.

## Coverage

Planned scenarios and open questions are in the
[workstream](../workstreams/xero-live-test-suite.md).
