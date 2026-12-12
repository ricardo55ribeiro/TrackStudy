# TrackStudy data and backups

## Back up or restore your data

In **Settings > Data**, check the database path, export your data as JSON or restore a backup. The app saves a safety copy beside the database before restore and validates the incoming backup before replacing local data.

SQLite databases and JSON backups are plaintext. Keep them private. Use **Export JSON** for a backup while the app is open. If you need to copy the SQLite database directly, quit the app first. [Sync and restore behaviour](SUPABASE.md#privacy-and-behavior)

The Today update uses SQLite schema 12 and writes JSON backup format 9. The upgrade creates an empty Today table. It preserves existing tasks, schedules, preferences and pending sync changes. Updated apps can import formats 2 through 9. Formats 2 through 4 leave existing to-do records intact. Restoring a backup that includes to-do data can remove topics and tasks from synced devices if they are absent from the backup. Formats 2 through 5 preserve archive decisions for categories they restore. [To-do backup and upgrade details](TODO_LIST_RELEASE.md#persistence-and-synchronization)

## Today

Use the arrows in **Today** to browse earlier or later dates. Select **+** below the final task to add incomplete To-Do tasks by topic or create a day-only task for the displayed date. Each date has its own flat list in the order you added the tasks. Select a row to set or clear its time, choose a colour or remove it. New items start without a time and use Black when scheduled.

Today stores a local calendar date and up to one wall-clock interval per item. A linked item takes its name and completion from the original To-Do task. Checking a linked item saves the original completion immediately. To-Do List keeps it in the active section for the usual five seconds, even if you switch tabs. Day-only items keep their own text and completion. Removed linked items can be added again with no interval and the default colour.

Daily Schedule shows planned items on their exact dates in the current Monday-to-Sunday week. Its PNG export includes dates in the weekday headings when the selected hours contain a Today interval. The Today tab opens on the current date and follows it at midnight. If you browse to another date, the displayed date stays in place. Select **Today** to return to the current date and resume following it.

Formats 2 through 8 leave existing Today records in place. If restoring To-Do data deletes a source, its linked Today entries become unavailable. Format 9 replaces the Today plan data. It records removals for omitted items, including cloud items first seen on the next full sync. If the restore recovers a permanently deleted source under a new ID, it restores the linked Today entry against that new source. Restoring a permanently removed day-only item from format 9 also uses a new ID. [Sync setup and compatibility](SUPABASE.md#database-setup)

## Weekly goal history

Weeks start on Monday in your local calendar. Changes to category defaults apply to the current and future weeks. Earlier goals keep their saved settings.

Manage bars from **Progress Bars**. Select a bar's name to edit or archive it. Drag the name on Windows or hold and drag it on Android to reorder bars. Click or tap the total under a bar to see individual entries. **Undo** reverses the latest active entry.

Archive a bar to leave it out of the entire current week in Progress Bars and the generated Weekly Review score. The app keeps all entries and undo records. Restore a bar from **Archived Bars** to include the entire restoration week. Earlier excluded weeks stay excluded. If you archive and restore a bar in the same week, the final choice applies to that whole week.

On upgrade from a version with only global category flags, disabled categories become archived. The upgrade records a baseline for the current week. Older weeks keep their historical snapshots because the old flags have no per-week history. Later archive and restore decisions carry forward across skipped or offline weeks and sync when you connect. [Cloud migration instructions](SUPABASE.md#database-setup)

## Tab visibility

Use **Settings > Tabs on this device** to show, hide or reorder tabs. Hiding a tab preserves its position and records. Keep at least one tab visible. The app opens the first visible tab on startup. These settings stay on the device.

Today is visible by default. The first upgrade inserts it after To-Do List in existing orders. Once saved, its position follows the device's custom order.
