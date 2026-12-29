-- The name that the person gives a passkey, to tell the phone from the laptop. NULL for the
-- passkeys from before this column.
ALTER TABLE passkeys ADD COLUMN name TEXT;
