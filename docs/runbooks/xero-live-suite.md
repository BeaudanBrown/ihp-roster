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
- Creates draft pay runs on its own calendars and never posts them. Each run
  deletes and replaces the timesheets of one made-up employee.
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

To check salaried payslips against a fresh pay template, delete the suite's draft
pay runs in Xero first. An existing draft can keep the pay template it was
created from, and the suite says when it reused one.

## Coverage

Planned scenarios and open questions are in the
[workstream](../workstreams/xero-live-test-suite.md).
