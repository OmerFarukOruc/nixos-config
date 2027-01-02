# Notification settings page (mockup)

Route: `/settings/notifications`. Component: `src/web/settings/NotificationSettings.tsx` (does not exist yet).

| Row | Control |
| --- | --- |
| New ticket assigned to me | Email toggle, push toggle |
| Customer replied | Email toggle, push toggle |
| Weekly summary | Email toggle, day-of-week select |

A Save button at the bottom calls `PUT /api/settings/notifications`. The mockup shows only the filled state.
