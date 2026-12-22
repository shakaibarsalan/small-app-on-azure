CREATE TABLE items (
    serial      text PRIMARY KEY,
    name        text NOT NULL,
    assigned_to text,
    added_at    timestamptz NOT NULL DEFAULT now()
);
