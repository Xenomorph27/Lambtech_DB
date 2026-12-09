"""The new website's form (www.lambtech.in, 2026-12): no phone field, and it asks for the
firm, the team size and the visitor's biggest day-to-day headache. The Desk takes the
phone as optional and keeps the other three in their own columns.
"""

import psycopg2.errors as pg
import pytest
from psycopg2.extras import Json

from conftest import as_role, make_enquiry, one, rows
from test_enquiries import SECRET, confirm, register_key

NEW_FORM = dict(
    p_secret=SECRET,
    p_name="Priya Sharma",
    p_email="priya@sharma.in",
    p_company="Sharma & Co.",
    p_team_size="6–15",
    p_message="GSTR-2B matching eats two days every month.",
    p_topic="Early access",
    p_page="/early-access.html",
    p_meta=Json({"referrer": "https://www.lambtech.in/"}),
    p_ip_hash="ip-hash-1",
)


def submit_new(db, role="anon", **over):
    args = {**NEW_FORM, **over}
    names = ", ".join(f"{k} => %s" for k in args)
    return as_role(db, role, f"select submit_enquiry({names})", list(args.values()))


def test_the_new_form_is_stored_without_a_phone(db):
    register_key(db)
    submit_new(db, p_company="  Sharma & Co. ")
    e = one(db, "select * from enquiries")
    assert e["phone"] is None
    assert (e["company"], e["team_size"], e["message"]) == ("Sharma & Co.", "6–15", "GSTR-2B matching eats two days every month.")
    assert (e["topic"], e["page"], e["status"]) == ("Early access", "/early-access.html", "new")


def test_a_blank_phone_counts_as_none(db):
    register_key(db)
    submit_new(db, p_phone="   ")
    assert one(db, "select phone from enquiries")["phone"] is None


def test_a_phone_that_is_given_is_still_checked(db):
    register_key(db)
    with pytest.raises(pg.RaiseException) as err:
        submit_new(db, p_phone="12345")
    assert "invalid_enquiry: phone" in str(err.value)


@pytest.mark.parametrize(
    "field, value",
    [("p_company", "c" * 201), ("p_team_size", "t" * 21), ("p_message", "m" * 4001)],
    ids=["company", "team_size", "message"],
)
def test_the_new_fields_have_limits(db, field, value):
    register_key(db)
    with pytest.raises(pg.RaiseException) as err:
        submit_new(db, **{field: value})
    assert "invalid_enquiry: " + field.removeprefix("p_") in str(err.value)
    assert one(db, "select count(*) as n from enquiries")["n"] == 0


def test_a_long_headache_fits(db):
    register_key(db)
    submit_new(db, p_message="m" * 4000)
    assert len(one(db, "select message from enquiries")["message"]) == 4000


def test_the_old_eight_argument_call_still_works(db):
    register_key(db)
    as_role(db, "anon", "select submit_enquiry(%s, %s, %s, %s, %s, %s, %s, %s)",
            [SECRET, "Priya", "priya@sharma.in", "+91 98765 43210", "Book", "/", Json({}), "h"])
    assert one(db, "select phone from enquiries")["phone"] == "+91 98765 43210"


def test_there_is_exactly_one_submit_enquiry(db):
    # Two overloads would make the website's named-argument call ambiguous.
    assert one(db, "select count(*) as n from pg_proc where proname = 'submit_enquiry'")["n"] == 1


def test_a_wrong_secret_is_still_refused(db):
    register_key(db)
    with pytest.raises(pg.RaiseException) as err:
        submit_new(db, p_secret="wrong")
    assert "intake_refused" in str(err.value)


def test_confirming_an_enquiry_without_a_phone(db):
    e = make_enquiry(db, phone=None, company="Sharma & Co.", message="Matching")
    lead_id = confirm(db, e, phone=None)
    contact = one(db, "select c.phone from leads l join contacts c on c.id = l.contact_id where l.id = %s", [lead_id])
    assert contact["phone"] is None


def test_anonymize_blanks_the_new_fields(db):
    e = make_enquiry(db, company="Sharma & Co.", team_size="6–15", message="Matching")
    lead_id = confirm(db, e)
    contact_id = one(db, "select contact_id from leads where id = %s", [lead_id])["contact_id"]
    rows(db, "select anonymize_contact(%s)", [contact_id])
    after = one(db, "select company, team_size, message, name from enquiries")
    assert after == {"company": None, "team_size": None, "message": None, "name": "Erased"}
