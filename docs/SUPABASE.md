# Optional Supabase synchronization

TrackStudy works offline without an account. To synchronize your own Windows and Android installations, configure a Supabase project and sign in with the same email/password account on both devices.

## Database setup

On a new project, run these migrations in order through Supabase's SQL Editor:

1. [001_initial.sql](../supabase/migrations/001_initial.sql)
2. [002_sync.sql](../supabase/migrations/002_sync.sql)
3. [003_causal_sync.sql](../supabase/migrations/003_causal_sync.sql)
4. [004_schedule_and_events.sql](../supabase/migrations/004_schedule_and_events.sql)
5. [005_journal_answers_schedule_description.sql](../supabase/migrations/005_journal_answers_schedule_description.sql)
6. [006_todo_list.sql](../supabase/migrations/006_todo_list.sql)
7. [007_progress_bar_archiving.sql](../supabase/migrations/007_progress_bar_archiving.sql)
8. [008_schedule_block_colours.sql](../supabase/migrations/008_schedule_block_colours.sql)
9. [009_monthly_event_colours.sql](../supabase/migrations/009_monthly_event_colours.sql)
10. [010_yellow_planning_colour.sql](../supabase/migrations/010_yellow_planning_colour.sql)
11. [011_today.sql](../supabase/migrations/011_today.sql)
12. [012_today_carryover.sql](../supabase/migrations/012_today_carryover.sql)

For an existing project, apply only missing migrations. Do not rerun applied migrations or remove existing tables. Versions 1.7.0 through 1.8.1 require all nine for synchronization. Installing first is safe for local use, but synchronization waits until the schema is available.

Migration 011 introduced Today after migration 010. Clients through 1.12 need migration 011. Use the 1.13 sequence below for new completion history and carryover.

### Upgrade to 1.13

1. Pause synchronization on your 1.12 installations. Exit the Windows tray process and stop the Android app and its hourly sync. Keep a database or JSON backup from each device with pending changes and a backup of the Supabase database.
2. In your project's SQL Editor, check that 011 is already applied and run the complete [012_today_carryover.sql](../supabase/migrations/012_today_carryover.sql) once. A successful transaction adds `trackstudy_merge_v13(text,jsonb)` and preserves the existing Today and To-Do records. You can check the RPC with `select to_regprocedure('public.trackstudy_merge_v13(text,jsonb)');`.
3. Replace the Windows portable application folder in place with the verified 1.13 bundle. Keep the 1.12 folder and pre-upgrade database snapshot. Install the signed 1.13 APK over the existing Android app to retain its data. Open each updated app once to upgrade local SQLite to schema 13.
4. On 1.13, choose **Settings > Sync > Sync now** on each device. Resume Android hourly sync after both devices have updated. Migration 012 rejects Today and To-Do writes from the 1.12 RPC. A 1.13 client checks the new columns before it applies cloud data or uploads changes.

Linked occurrences share the original To-Do UUID. Standalone occurrences share the UUID of their first date. New occurrences derive their IDs from that logical UUID and the destination date. The merge retains existing canonical linked IDs and uses independent versions for order, time, colour, text and explicit completion. A removal wins over stale edits. A linked task can be added again after a device receives the removal.

A completion records the plan date and the local date and UTC time of the edit. If another device generated a carryover after an earlier completion, an untouched automatic occurrence is suppressed. A retrospective completion made on or after the carried date keeps the existing occurrence visible and completes it. Explicitly planned or edited occurrences remain visible and keep their schedule. Different local dates on devices can change when a carryover becomes visible. Use correctly configured local dates and time zones for consistent rollover timing.

Apply migration 010 and update both apps before syncing Yellow schedule blocks or academic events.

For Monthly View colours and Black, apply `supabase/migrations/009_monthly_event_colours.sql` once after 008. It adds academic event colours, extends the schedule colour constraint and preserves existing colours, sync histories, RLS and all causal merge rules. Omitted colours from older clients preserve existing values and default new records to Blue. Version 1.7.0 checks the academic colour column before applying any pull or uploading changes, so an unprepared cloud leaves local edits safe and pending.

Upgrade every syncing Windows and Android installation to **1.7.0 or newer before saving Black schedule blocks**. Version 1.6.0 validates only four schedule colours and cannot synchronize a Black block. Server-side omission compatibility cannot make that older parser understand Black. Installing 1.7.0 first is safe for local use; after applying 009, retry **Sync now** on each device. Backup format 8 also requires an updated app for restore. This release does not access or migrate a live project automatically.

For Daily Schedule colours, apply `supabase/migrations/008_schedule_block_colours.sql` once after 007. It adds the validated `colour` field with a Blue default and replaces `public.trackstudy_merge` while preserving the earlier causal and category-archiving rules. Older clients that omit colour preserve the stored value on updates and create Blue blocks. Updated clients explicitly check the new column before applying cloud data or uploading changes, including when the cloud table is empty. After applying the migration, retry **Sync now**. This release does not apply SQL automatically.

To apply the Progress Bars update, open the intended project's **SQL Editor**, confirm migrations 001 through 006 are already applied and create a new query. Paste the complete contents of `supabase/migrations/007_progress_bar_archiving.sql`, including `begin;` and `commit;`, and run it once. Then run the verification queries below and choose **Settings > Sync > Sync now** on both updated applications. Update both clients before using the new archive behavior: older applications do not understand weekly inclusion.

```sql
select relrowsecurity from pg_class
where oid = 'public.category_states'::regclass;

select policyname, cmd, roles from pg_policies
where schemaname = 'public' and tablename = 'category_states';

select to_regprocedure('public.trackstudy_category_state(uuid,uuid)'),
       to_regprocedure('public.trackstudy_category_cache()'),
       to_regprocedure('public.trackstudy_refresh_category_cache()');
```

Expect RLS enabled, authenticated SELECT/INSERT/UPDATE policies and three non-null function names. The migration preserves all existing records and adds no historical backfill. Clients initialize an upgrade-week baseline using their local calendar. Historical inclusion before that boundary remains based on existing goal snapshots because earlier archive/restore decisions are not recoverable.

The `category_states` table stores one decision per category/week using the existing causal histories and deterministic version/writer conflict resolution. Explicit archive/restore decisions override automatic upgrade baselines. The latest explicit decision at or before a week controls inclusion until the next decision, even when no goal exists or an offline client uploads a late goal. Both SQLite and PostgreSQL derive the legacy category flags from the same lifecycle ordering, preventing independent category edits from undoing weekly decisions. Goals, entries and manually written reviews are retained.

Enable email/password authentication and create your user in Supabase Authentication. For a manually created personal account, confirm the user as part of that setup. TrackStudy has no registration screen; public sign-ups can be disabled for a personal project. See Supabase's [password authentication documentation](https://supabase.com/docs/guides/auth/passwords).

## Client configuration

Copy `.env.example` to `.env.local` at the project root and set:

```dotenv
SUPABASE_URL=https://YOUR_PROJECT.supabase.co
SUPABASE_PUBLISHABLE_KEY=sb_publishable_YOUR_PUBLIC_KEY
```

Keep `.env.local` out of Git. The run/build helpers include only these public client values; never use a service-role key, secret key, database password or authentication token. Rebuild the app after changing configuration. Without these values, the app operates locally.

Open **Settings → Sync → Sign in**. On a new device, sign in before entering independent data to adopt the existing cloud dataset. If both installations already contain edits, review the first-sync choice rather than assuming one dataset can be discarded. TrackStudy writes a local safety backup before the first authenticated merge.

## Privacy and behavior

- All twelve private tables enforce per-user RLS. The merge RPC uses the caller's privileges and authenticated ownership. The Today source reference requires the same account as the original task.
- Records save to SQLite immediately. Pending edits survive restarts and retry after network failures. Changes merge by UUID and causal history; genuine concurrent conflicts retain recovery copies. Repeated synchronization does not create a new entry for an existing UUID.
- Local data binds to its account/project. Sign-out removes the saved session but retains local records and pending changes. Use a separate OS profile/device for a separate account.
- Session credentials use platform secure storage. SQLite databases and JSON backups are not encrypted; keep them private. Backups do not contain authentication tokens.
- Tab order, tab visibility, theme and Windows background/startup preferences remain local. Android can suspend synchronization until the app resumes.
- Restore keeps cloud tombstones. For older features, cloud records missing from a restored backup can return on a later sync. Formats 5 and later mark omitted To-Do rows as deleted. Formats 2 through 4 leave To-Do data unchanged. Format 9 also marks omitted Today items as removed, including cloud-only items in the first full pull after restore.
- To-do topics and tasks use permanent deletion timestamps. Deletion wins over concurrent edits and late tasks inherit their deleted topic's timestamp. Explicit backup recovery gives previously deleted to-do records new IDs so stale devices cannot revive the original records. Older backups preserve to-do data because they never contained it.
- Explicit Windows `--data-dir` test/demo launches disable cloud sign-in and sync, keeping fixtures separate from a saved account.

After setup, compare records on both devices and confirm that pending changes clear. A missing-migration error keeps local work pending: apply the missing SQL and retry **Sync now**.

## Local policy checks

```powershell
npm install --prefix .tools/sql-test --no-audit --no-fund @electric-sql/pglite@0.5.8
node tool/test-supabase.mjs
```

The harness applies all migrations in an isolated PostgreSQL runtime and tests ownership, anonymous access, cross-user writes/references, conflicts and idempotency. It does not connect to or verify the configuration of a live Supabase project.
