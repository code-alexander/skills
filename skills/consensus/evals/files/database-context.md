# Database constraints

- One local process uses the database.
- The database holds at most 5,000 rows.
- The tool must work without network access.
- Backups must be easy to copy to another laptop.
- The team already operates PostgreSQL, but this tool does not share its data.
- A move must preserve existing records and include a rollback plan.
