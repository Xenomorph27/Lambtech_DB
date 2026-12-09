-- LambTech Desk: enquiries from the new website (www.lambtech.in, December 2026).
--
-- The new early-access form has no phone field. It asks for the firm, the team
-- size and the visitor's biggest day-to-day headache instead. So:
--   - phone becomes optional (still checked when one is given);
--   - company, team_size and message get their own columns (meta stays for
--     tracking details and keeps its 2 KB cap);
--   - submit_enquiry takes the three new fields. It is dropped and recreated,
--     not replaced: adding parameters to an existing function would leave two
--     overloads, and the website's named-argument call would become ambiguous.
--     The old eight-argument call still works, so the previous site keeps working.
--   - anonymize_contact also blanks the new columns.

alter table enquiries alter column phone drop not null;
alter table enquiries add column company   text;
alter table enquiries add column team_size text;
alter table enquiries add column message   text;

drop function submit_enquiry(text, text, text, text, text, text, jsonb, text);

create function submit_enquiry(
  p_secret    text,
  p_name      text,
  p_email     text,
  p_phone     text  default null,
  p_topic     text  default null,
  p_page      text  default null,
  p_meta      jsonb default '{}'::jsonb,
  p_ip_hash   text  default null,
  p_company   text  default null,
  p_team_size text  default null,
  p_message   text  default null
) returns void
language plpgsql
security definer
set search_path = public, extensions, pg_temp
as $$
declare
  v_name    text  := btrim(coalesce(p_name, ''));
  v_email   text  := btrim(coalesce(p_email, ''));
  v_phone   text  := nullif(btrim(coalesce(p_phone, '')), '');
  v_topic   text  := nullif(btrim(coalesce(p_topic, '')), '');
  v_page    text  := nullif(btrim(coalesce(p_page, '')), '');
  v_meta    jsonb := coalesce(p_meta, '{}'::jsonb);
  v_company text  := nullif(btrim(coalesce(p_company, '')), '');
  v_team    text  := nullif(btrim(coalesce(p_team_size, '')), '');
  v_message text  := nullif(btrim(coalesce(p_message, '')), '');
  v_digits  integer;
begin
  -- Only the website's server knows the secret; the public key alone is not enough.
  if p_secret is null or not exists (
    select from enquiry_intake_keys
     where sha256 = encode(sha256(convert_to(p_secret, 'UTF8')), 'hex')
  ) then
    raise exception 'intake_refused' using errcode = 'P0001';
  end if;

  if char_length(v_name) not between 1 and 200 then
    raise exception 'invalid_enquiry: name' using errcode = 'P0001';
  end if;
  if char_length(v_email) > 254 or v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
    raise exception 'invalid_enquiry: email' using errcode = 'P0001';
  end if;
  if v_phone is not null then
    v_digits := char_length(regexp_replace(v_phone, '\D', '', 'g'));
    if char_length(v_phone) > 30 or v_digits not between 7 and 15 then
      raise exception 'invalid_enquiry: phone' using errcode = 'P0001';
    end if;
  end if;
  if char_length(coalesce(v_topic, '')) > 200 then
    raise exception 'invalid_enquiry: topic' using errcode = 'P0001';
  end if;
  if char_length(coalesce(v_page, '')) > 300 then
    raise exception 'invalid_enquiry: page' using errcode = 'P0001';
  end if;
  if jsonb_typeof(v_meta) <> 'object' or octet_length(v_meta::text) > 2048 then
    raise exception 'invalid_enquiry: meta' using errcode = 'P0001';
  end if;
  if char_length(coalesce(v_company, '')) > 200 then
    raise exception 'invalid_enquiry: company' using errcode = 'P0001';
  end if;
  if char_length(coalesce(v_team, '')) > 20 then
    raise exception 'invalid_enquiry: team_size' using errcode = 'P0001';
  end if;
  if char_length(coalesce(v_message, '')) > 4000 then
    raise exception 'invalid_enquiry: message' using errcode = 'P0001';
  end if;

  -- A double click or a retried request: the first row stands.
  if exists (
    select from enquiries
     where email = v_email::extensions.citext
       and topic is not distinct from v_topic
       and created_at > now() - interval '10 minutes'
  ) then
    return;
  end if;

  if p_ip_hash is not null and (
    select count(*) from enquiries
     where ip_hash = p_ip_hash and created_at > now() - interval '1 hour'
  ) >= 5 then
    raise exception 'rate_limited' using errcode = 'P0001';
  end if;

  insert into enquiries (name, email, phone, topic, page, meta, ip_hash, company, team_size, message)
  values (v_name, v_email, v_phone, v_topic, v_page, v_meta, p_ip_hash, v_company, v_team, v_message);
end $$;

revoke all on function submit_enquiry(text, text, text, text, text, text, jsonb, text, text, text, text)
  from public, anon, authenticated;
grant execute on function submit_enquiry(text, text, text, text, text, text, jsonb, text, text, text, text) to anon;

-- Erasure: as before, plus the new columns.
create or replace function anonymize_contact(p_contact_id uuid) returns void
language plpgsql
set search_path = public, extensions, pg_temp
as $$
declare
  person contacts%rowtype;
  placeholder extensions.citext := 'anonymized-' || replace(p_contact_id::text, '-', '') || '@invalid.local';
begin
  select * into person from contacts where id = p_contact_id;
  if person.id is null then
    raise exception 'Contact % not found', p_contact_id using errcode = 'P0002';
  end if;
  if person.is_anonymized then
    return;
  end if;

  insert into suppressions (email, reason, source)
  values (person.email, 'erased', 'anonymize_contact')
  on conflict (email) do update set reason = 'erased', source = 'anonymize_contact';

  if person.secondary_email is not null then
    insert into suppressions (email, reason, source)
    values (person.secondary_email, 'erased', 'anonymize_contact')
    on conflict (email) do update set reason = 'erased', source = 'anonymize_contact';
  end if;

  update emails_sent
     set to_email = placeholder, subject = 'Erased', body_text = null
   where contact_id = p_contact_id;
  update responses
     set from_email = null, subject = null, body_text = null
   where contact_id = p_contact_id;
  update enquiries
     set name = 'Erased', email = placeholder, phone = 'erased',
         company = null, team_size = null, message = null,
         meta = '{}'::jsonb, notes = null, ip_hash = null,
         status = case when status in ('new', 'contacted') then 'rejected'::enquiry_status else status end
   where contact_id = p_contact_id
      or email = person.email
      or (person.secondary_email is not null and email = person.secondary_email);
  update contacts
     set full_name = 'Anonymized contact',
         email = placeholder,
         secondary_email = null,
         phone = null,
         secondary_phone = null,
         job_title = null,
         source_detail = null,
         notes = null,
         is_anonymized = true
   where id = p_contact_id;
end $$;

revoke all on function anonymize_contact(uuid) from public, anon, authenticated;

notify pgrst, 'reload schema';
