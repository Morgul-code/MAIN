# M5.4 first real connector — Todoist read-only

MAIN can read the owner's Todoist **overdue** and **today** tasks on demand, sorted overdue first then by priority and due date. Calendar and Gmail are still simulators.

The user must supply their own Todoist token in the app, not in chat or through an assistant. See [getting your API token](https://www.todoist.com/help/todoist/integrations/find-your-api-token-Jpzx9IIlB). The token itself has broad account permissions, but this implementation only issues HTTPS GET requests to the fixed [Todoist API v1 task filter endpoint](https://developer.todoist.com/api/v1/). There is no automatic fetch, model tool, retry, URL override, or write route. Token storage in the profile-scoped, device-only Keychain is optional and explicit.

The preview shows live titles, priority, date, and recurrence flag without requesting comments, attachments, or other project metadata. Pagination is bounded; failed pages produce no partial preview. The API applies both filters separately and duplicate IDs are merged. Full-day dates are interpreted as the end of the given Moscow-time day, matching the existing planner; floating and UTC timestamps are distinguished.

The optional **Copy to MAIN** button appends the checked non-recurring entries as local tasks in one encrypted replica write, retaining Todoist ID as source and respecting local permissions; a separate confirmation is required. Existing tasks are not silently replaced or duplicated. The actual Todoist account is unchanged. Copies do not sync back or refresh later; recurring tasks and unparseable dates remain read-only. Where present, Todoist's explicit deadline is copied as MAIN's due date, otherwise its scheduled due date. No automatic time block is invented.

Five portable tests of the exact request/response contract and date conversion passed using synthetic fixtures. Native persistence, signing and UI tests remain separate; no real token or account was used to develop this feature.
