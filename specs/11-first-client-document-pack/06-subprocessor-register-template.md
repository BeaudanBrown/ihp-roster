# Subprocessor Register Template

## Purpose

Maintain a current list of third parties that handle or may access customer data.

## Template

| Vendor | Purpose | Data categories | Region / country | Customer-facing? | Contract owner | Notes |
| --- | --- | --- | --- | --- | --- | --- |
| `[hosting provider]` | Hosting | All service data | `[region]` | No | `[name]` | `[notes]` |
| `[email provider]` | Transactional email | Account/contact data | `[region]` | Yes | `[name]` | `[notes]` |
| `[logging provider]` | Logs / monitoring | Technical logs, limited metadata | `[region]` | No | `[name]` | `[notes]` |
| `[support tool]` | Support | Support interactions | `[region]` | Yes | `[name]` | `[notes]` |
| Stripe | Subscription billing and hosted payment processing | Billing contact/payment data handled by Stripe; app stores Stripe IDs and subscription metadata | See Stripe documentation / account configuration | Yes | `[name]` | Add before launch if Stripe Billing is enabled |
| Google (Calendar) | Copies published shifts to a calendar the worker chooses to connect | Shift type, venue, roster group, shift times and a Bepis link; app stores an encrypted credential and calendar and event IDs | See Google documentation; may be outside Australia | Yes | `[name]` | Worker opt-in; no access to other calendars |

## Review rules

- Update when adding, changing or removing a service provider.
- Review before onboarding each new paying customer.
- Check whether any provider involves offshore handling or disclosure.
