# TrackStudy data and backups

## Back up or restore your data

In **Settings > Data**, check the database path, export your data as JSON or restore a backup. The app saves a safety copy beside the database before restore and validates the incoming backup before replacing local data.

SQLite databases and JSON backups are plaintext. Keep them private. Use **Export JSON** for a backup while the app is open. If you need to copy the SQLite database directly, quit the app first. [Sync and restore behaviour](SUPABASE.md#privacy-and-behavior)

TrackStudy 1.13 upgrades SQLite to schema 13 on the first normal launch. It preserves existing tasks, schedules, preferences and pending sync changes. The app writes JSON format 10 and accepts formats 2 through 10. Format 10 preserves dated decisions, the links between carried occurrences and removal records. Formats 2 through 4 leave To-Do records intact. Formats 2 through 5 preserve archive decisions for restored categories. [To-Do backup and upgrade details](TODO_LIST_RELEASE.md#persistence-and-synchronization)

## Today

Use the arrows in **Today** to browse earlier or later dates. Select **+** below the final task to add incomplete To-Do tasks by topic or create a standalone task. Drag the task name on Windows. On Android, hold the task name and then drag. Each date saves its own order. Select a task to set or clear its time, choose a colour or remove it.

Unfinished tasks carry forward when the local calendar day starts. A carryover is a new occurrence of the same task. It keeps the colour and joins the end of the new day's plan in the previous day's order. Assign a new time if you want it in today's schedule. TrackStudy fills missed days on startup, resume or sync. Removing today's occurrence stops that chain. Adding a linked task again resumes it.

Each occurrence has its own checkbox. Completing an earlier occurrence also completes existing later occurrences through the current date. Reopening an occurrence reverses completion attributable to that action and preserves independent later decisions. Future plans allow editing and reordering until their checkboxes become available on their dates. Completing a linked occurrence updates the original To-Do task with the usual five-second undo window. Completing or restoring through To-Do affects the current day while keeping earlier dates intact.

Schema 12 and format 9 linked records retain their previously visible completion as a snapshot. Older data contains no per-day decision history. Existing plans for the first local 1.13 day and later are eligible for carryover. Devices share eligibility on the occurrence, so an eligible copy can continue to carry after a later installation upgrade. Existing historical standalone and linked entries remain available in Today on their saved dates.

Daily Schedule shows planned items on their exact dates in the current Monday-to-Sunday week. Its PNG export includes dates in the weekday headings when the selected hours contain a Today interval. The Today tab opens on the current date and follows it at midnight. If you browse to another date, the displayed date stays in place. Select **Today** to return to the current date and resume following it.

Formats 2 through 8 leave Today plans in place. Formats 9 and 10 replace the Today plan and record removals for omitted items, including cloud items first seen on the next full sync. If a restore recovers a permanently deleted source under a new ID, it updates the restored links. A permanently removed standalone lineage can be recovered with new IDs. [Sync setup and compatibility](SUPABASE.md#upgrade-to-113)

For a Windows rollback, keep both the old portable folder and the pre-upgrade SQLite snapshot, including any WAL and SHM files that were present when TrackStudy quit. After the first 1.13 launch, replacing the executable alone cannot open a schema 13 database with 1.12. A database rollback restores the snapshot date. Retain the newer database separately if it has changes you may need.

## Weekly goal history

Weeks start on Monday in your local calendar. Changes to category defaults apply to the current and future weeks. Earlier goals keep their saved settings.

Manage bars from **Progress Bars**. Select a bar's name to edit or archive it. Drag the name on Windows or hold and drag it on Android to reorder bars. Click or tap the total under a bar to see individual entries. **Undo** reverses the latest active entry.

Archive a bar to leave it out of the entire current week in Progress Bars and the generated Weekly Review score. The app keeps all entries and undo records. Restore a bar from **Archived Bars** to include the entire restoration week. Earlier excluded weeks stay excluded. If you archive and restore a bar in the same week, the final choice applies to that whole week.

On upgrade from a version with only global category flags, disabled categories become archived. The upgrade records a baseline for the current week. Older weeks keep their historical snapshots because the old flags have no per-week history. Later archive and restore decisions carry forward across skipped or offline weeks and sync when you connect. [Cloud migration instructions](SUPABASE.md#database-setup)

## Tab visibility

Use **Settings > Tabs on this device** to show, hide or reorder tabs. Hiding a tab preserves its position and records. Keep at least one tab visible. The app opens the first visible tab on startup. These settings stay on the device.

Today is visible by default. The first upgrade inserts it after To-Do List in existing orders. Once saved, its position follows the device's custom order.
