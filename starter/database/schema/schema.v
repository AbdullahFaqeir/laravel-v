// Module schema embeds the schema dumps that schema:dump writes, such as
// default-schema.sql, so migrate can build a new database from the binary
// after schema:dump --prune deletes the migrations. schema:dump rewrites
// this file to list every dump in this directory.
module schema

// dumps holds the application's schema dumps, by file name.
pub const dumps = map[string]string{}
