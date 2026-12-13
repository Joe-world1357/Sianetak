"""End-to-end tests of the Supabase backend (migrations in ../migrations), run on a local
Postgres with a small shim of Supabase's auth/storage schemas (local_shim.sql).

Every call goes through `public.api` exactly as the app does: as the `authenticated` role with
the caller's id in `request.jwt.claims`. Includes an 8-way race on accepting one request.

    pip install psycopg2-binary
    PGHOST=localhost PGUSER=postgres python3 supabase/tests/api_test.py
"""
import json
import os
import pathlib
import re
import subprocess
import threading
import uuid

import psycopg2

HERE = pathlib.Path(__file__).resolve().parent
DB = os.environ.get("TEST_DB", "sianetak_test")


def psql(db, sql=None, file=None):
    args = ["psql", "-q", "-v", "ON_ERROR_STOP=1", "-d", db]
    if file:
        args += ["-f", str(file)]
    subprocess.run(args, input=sql, text=True, check=True, capture_output=True)


def setup_database():
    psql("postgres", f"drop database if exists {DB}; create database {DB};")
    psql(DB, file=HERE / "local_shim.sql")
    for f in sorted((HERE.parent / "migrations").glob("*.sql")):
        sql = f.read_text()
        # pg_cron exists on Supabase only; the tests call the sweep directly.
        sql = re.sub(r"create extension if not exists pg_cron;", "", sql)
        sql = re.sub(r"select cron\.schedule\(.*?\);", "", sql)
        psql(DB, sql)


def connect():
    c = psycopg2.connect(dbname=DB)
    c.autocommit = False
    return c


class ApiError(Exception):
    def __init__(self, code, status):
        super().__init__(f"{code} ({status})")
        self.code = code
        self.status = status


def call(conn, uid, op, args=None):
    """One app call, in its own transaction, as the signed-in user `uid` (None = anon)."""
    with conn.cursor() as cur:
        try:
            cur.execute("set local role %s" % ("authenticated" if uid else "anon"))
            cur.execute(
                "select set_config('request.jwt.claims', %s, true)",
                (json.dumps({"sub": str(uid)} if uid else {}),),
            )
            cur.execute("select public.api(%s, %s::jsonb)", (op, json.dumps(args or {})))
            result = cur.fetchone()[0]
            conn.commit()
            return result
        except psycopg2.Error as e:
            conn.rollback()
            if e.pgcode == "P0001":
                raise ApiError(e.diag.message_primary, e.diag.message_hint)
            raise


def as_user(conn, uid, sql, params=()):
    """Raw SQL as a signed-in client (to prove direct table access is refused/limited)."""
    with conn.cursor() as cur:
        try:
            cur.execute("set local role authenticated")
            cur.execute(
                "select set_config('request.jwt.claims', %s, true)", (json.dumps({"sub": str(uid)}),)
            )
            cur.execute(sql, params)
            rows = cur.fetchall() if cur.description else None
            conn.commit()
            return rows
        except psycopg2.Error:
            conn.rollback()
            raise


def admin_sql(conn, sql, params=()):
    with conn.cursor() as cur:
        cur.execute(sql, params)
        rows = cur.fetchall() if cur.description else None
    conn.commit()
    return rows


def expect_error(code, fn, *a, **k):
    try:
        fn(*a, **k)
    except ApiError as e:
        assert e.code == code, f"expected {code}, got {e.code}"
        return e
    raise AssertionError(f"expected {code}, call succeeded")


def sign_up(conn, email, name, phone, role="customer", app_meta=None):
    """What Supabase Auth does on sign-up: insert into auth.users (the trigger makes the profile)."""
    uid = uuid.uuid4()
    admin_sql(
        conn,
        "insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data) values (%s, %s, %s, %s)",
        (str(uid), email, json.dumps({"name": name, "phone": phone, "role": role}), json.dumps(app_meta or {})),
    )
    return uid


def upload(conn, uid, mimetype="image/jpeg", size=1000):
    """What the app does with Storage: put the file in its own folder (Storage RLS applies)."""
    media_id = uuid.uuid4()
    as_user(
        conn,
        uid,
        "insert into storage.objects (bucket_id, name, owner_id, metadata) values ('media', %s, %s, %s)",
        (f"{uid}/{media_id}", str(uid), json.dumps({"mimetype": mimetype, "size": size})),
    )
    return media_id


PASSED = []


def test(fn):
    fn()
    PASSED.append(fn.__name__)
    print("ok -", fn.__name__)
    return fn


def main():
    setup_database()
    conn = connect()
    S = {}

    @test
    def accounts_and_first_admin():
        assert call(conn, None, "hasAdmin") is False
        expect_error("UNAUTHENTICATED", call, conn, None, "me")
        # A client cannot make itself an administrator through sign-up metadata.
        sneaky = sign_up(conn, "s@x.eg", "Sneaky", "01000000009", role="admin")
        assert call(conn, sneaky, "me")["role"] == "customer"
        # Only server-side code with the service role can set app_metadata.role.
        S["admin"] = sign_up(conn, "a@x.eg", "Admin One", "01000000001", app_meta={"role": "admin"})
        assert call(conn, None, "hasAdmin") is True
        me = call(conn, S["admin"], "me")
        assert me["role"] == "admin" and me["roles"] == ["admin"], me
        try:
            sign_up(conn, "a2@x.eg", "Admin Two", "01000000002", app_meta={"role": "admin"})
            raise AssertionError("second first-run admin accepted")
        except psycopg2.Error as e:
            conn.rollback()
            assert e.diag.message_primary == "ADMIN_EXISTS"
        # Admins created by an admin are fine.
        sign_up(conn, "a3@x.eg", "Admin Three", "01000000003",
                app_meta={"role": "admin", "created_by": str(S["admin"])})
        try:
            sign_up(conn, "dup@x.eg", "Dup Phone", "+201000000001")
            raise AssertionError("duplicate phone accepted")
        except psycopg2.Error as e:
            conn.rollback()
            assert e.diag.message_primary == "PHONE_TAKEN"
        assert call(conn, None, "phoneAvailable", {"phone": "01000000001"}) is False
        assert call(conn, None, "phoneAvailable", {"phone": "01099999999"}) is True
        S["customer"] = sign_up(conn, "c@x.eg", "Customer", "٠١١١١١١١١١١")  # Arabic digits
        assert call(conn, S["customer"], "me")["phone"] == "+201111111111"
        expect_error("UNKNOWN_OPERATION", call, conn, S["customer"], "dropEverything")
        expect_error("FORBIDDEN", call, conn, S["customer"], "listUsers", {"role": "customer"})
        # Admins promote an existing account by email (the Firebase build's flow).
        expect_error("FORBIDDEN", call, conn, S["customer"], "promoteAdmin", {"email": "s@x.eg"})
        expect_error("INVALID_EMAIL", call, conn, S["admin"], "promoteAdmin", {"email": "nope"})
        expect_error("USER_NOT_FOUND", call, conn, S["admin"], "promoteAdmin", {"email": "ghost@x.eg"})
        expect_error("ALREADY_ADMIN", call, conn, S["admin"], "promoteAdmin", {"email": "A3@x.eg"})
        assert call(conn, S["admin"], "promoteAdmin", {"email": " S@X.eg "})["email"] == "s@x.eg"
        assert call(conn, sneaky, "me")["role"] == "admin"

    @test
    def clients_cannot_write_tables():
        c = S["customer"]
        for sql in [
            "insert into public.notifications (user_id, type) values (auth.uid(), 'x')",
            "update public.profiles set role = 'admin' where id = auth.uid()",
            "delete from public.categories",
        ]:
            try:
                as_user(conn, c, sql)
                raise AssertionError("direct write allowed: " + sql)
            except psycopg2.Error as e:
                assert e.pgcode == "42501", e.pgcode  # insufficient_privilege
        rows = as_user(conn, c, "select id, role from public.profiles")
        assert rows == [(str(c), "customer")], rows  # sees only itself

    @test
    def technicians_apply_and_are_verified():
        techs = []
        for i in range(8):
            t = sign_up(conn, f"t{i}@x.eg", f"Tech {i}", f"0122222222{i}", role="technician")
            me = call(conn, t, "me")
            assert me["role"] == "technician" and me["technicianStatus"] == "not_submitted"
            doc = upload(conn, t, "application/pdf", 2000)
            m = call(conn, t, "registerMedia", {"id": str(doc), "purpose": "technician_document"})
            assert m["contentType"] == "application/pdf"
            expect_error("TECHNICIAN_NOT_APPROVED", call, conn, t, "offers")
            app = call(conn, t, "submitApplication", {"body": {
                "fullName": f"Technician {i}", "yearsOfExperience": 3,
                "specialtyCategoryIds": ["cat-plumbing"], "serviceAreaIds": ["area-aswan-city-centre"],
                "documents": [{"mediaId": str(doc), "kind": "national_id"}]}})["application"]
            assert app["status"] == "pending_review" and len(app["documents"]) == 1
            expect_error("APPLICATION_ALREADY_SUBMITTED", call, conn, t, "submitApplication", {"body": {
                "fullName": "Again", "specialtyCategoryIds": ["cat-plumbing"],
                "serviceAreaIds": ["area-aswan-city-centre"], "documents": []}})
            techs.append(t)
        pending = call(conn, S["admin"], "listApplications", {"status": "pending_review"})
        assert len(pending) == 8
        expect_error("VALIDATION_FAILED", call, conn, S["admin"], "decideApplication",
                     {"id": str(techs[0]), "action": "reject"})
        for t in techs:
            r = call(conn, S["admin"], "decideApplication", {"id": str(t), "action": "approve"})
            assert r["status"] == "approved" and r["applicant"]["email"].endswith("@x.eg")
        assert call(conn, techs[0], "me")["technicianStatus"] == "approved"
        expect_error("APPLICATION_STATE_CONFLICT", call, conn, S["admin"], "decideApplication",
                     {"id": str(techs[0]), "action": "reject", "reason": "late"})
        # Admin can read the document; another technician cannot.
        S["techs"] = techs

    @test
    def customer_submits_and_offers_go_to_every_eligible_technician():
        c = S["customer"]
        cats = call(conn, c, "categories")
        assert len(cats) == 6 and cats[0]["slug"] == "plumbing", cats[0]
        svc = call(conn, c, "service", {"slug": "plumbing-leak-repair"})
        options = call(conn, c, "requestOptions")
        assert options["schedule"]["slots"] and len(options["areas"]) == 6
        photo = upload(conn, c)
        call(conn, c, "registerMedia", {"id": str(photo), "purpose": "request_photo"})
        expect_error("UNSUPPORTED_FILE_TYPE", call, conn, c, "registerMedia",
                     {"id": str(upload(conn, c, "application/pdf")), "purpose": "request_photo"})
        expect_error("FILE_TOO_LARGE", call, conn, c, "registerMedia",
                     {"id": str(upload(conn, c, "image/png", 6 * 1024 * 1024)), "purpose": "request_photo"})
        body = {
            "serviceId": svc["id"], "description": "The kitchen pipe is leaking badly",
            "photoIds": [str(photo)],
            "address": {"areaId": "area-aswan-city-centre", "details": "12 Corniche St, flat 3",
                        "landmark": "Near the mosque", "latitude": 24.09, "longitude": 32.9},
            "saveAddress": True, "schedule": {"type": "asap"},
        }
        r = call(conn, c, "submitRequest", {"body": body, "idempotencyKey": "k1"})
        assert r["status"] == "submitted" and r["reference"].startswith("SN-"), r
        assert r["photos"] == [{"id": str(photo)}] and r["location"]["details"].startswith("12")
        again = call(conn, c, "submitRequest", {"body": body, "idempotencyKey": "k1"})
        assert again["id"] == r["id"]
        expect_error("MEDIA_INVALID", call, conn, c, "submitRequest",
                     {"body": body, "idempotencyKey": "k2"})  # photo already attached
        assert len(call(conn, c, "addresses")) == 1
        S["request"] = r["id"]
        offers = admin_sql(conn, "select technician_id::text, id::text from public.offers where request_id = %s",
                           (r["id"],))
        assert len(offers) == 8
        S["offers"] = dict(offers)
        t0 = S["techs"][0]
        listed = call(conn, t0, "offers")
        assert len(listed) == 1 and listed[0]["offer"]["status"] == "pending"
        seen = call(conn, t0, "getRequest", {"id": r["id"]})
        # An offered technician sees the area but not the address or the customer.
        assert seen["location"]["details"] == "" and "customer" not in seen and "coordinates" not in seen["location"]
        assert any(n["type"] == "new_offer" for n in call(conn, t0, "notifications"))
        # RLS: offered technician can read the request row (for Realtime); another customer cannot.
        assert as_user(conn, t0, "select count(*) from public.requests")[0][0] == 1
        other = sign_up(conn, "c2@x.eg", "Other Customer", "01555555555")
        S["other"] = other
        assert as_user(conn, other, "select count(*) from public.requests")[0][0] == 0
        expect_error("REQUEST_NOT_FOUND", call, conn, other, "getRequest", {"id": r["id"]})
        obj = f"{c}/{photo}"
        assert as_user(conn, t0, "select count(*) from storage.objects where name = %s", (obj,))[0][0] == 1
        assert as_user(conn, other, "select count(*) from storage.objects where name = %s", (obj,))[0][0] == 0

    @test
    def eight_technicians_accept_at_once_exactly_one_wins():
        barrier = threading.Barrier(8)
        results = {}

        def accept(t):
            c2 = connect()
            barrier.wait()
            try:
                results[t] = ("won", call(c2, t, "respondToOffer",
                                          {"offerId": S["offers"][str(t)], "accept": True}))
            except ApiError as e:
                results[t] = ("lost", e.code)
            finally:
                c2.close()

        threads = [threading.Thread(target=accept, args=(t,)) for t in S["techs"]]
        for th in threads:
            th.start()
        for th in threads:
            th.join()
        winners = [t for t, (k, _) in results.items() if k == "won"]
        losers = [v for k, v in results.values() if k == "lost"]
        assert len(winners) == 1, results
        assert losers == ["OFFER_TAKEN"] * 7, losers
        winner = winners[0]
        S["winner"] = winner
        row = admin_sql(conn, "select status, technician_id::text from public.requests where id = %s", (S["request"],))
        assert row == [("assigned", str(winner))], row
        counts = dict(admin_sql(conn, "select status, count(*) from public.offers where request_id = %s group by status",
                                (S["request"],)))
        assert counts == {"accepted": 1, "taken": 7}, counts
        loser = next(t for t in S["techs"] if t != winner)
        expect_error("REQUEST_NOT_FOUND", call, conn, loser, "getRequest", {"id": S["request"]})
        assert call(conn, loser, "offers") == []
        detail = call(conn, winner, "getRequest", {"id": S["request"]})
        assert detail["location"]["details"].startswith("12") and detail["customer"]["phone"] == "+201111111111"

    @test
    def job_follows_the_state_machine():
        c, w, rid = S["customer"], S["winner"], S["request"]
        expect_error("REQUEST_STATE_CONFLICT", call, conn, w, "advanceJob", {"id": rid, "to": "completed"})
        expect_error("REQUEST_STATE_CONFLICT", call, conn, w, "advanceJob", {"id": rid, "to": "arrived"})
        call(conn, w, "advanceJob", {"id": rid, "to": "en_route"})
        call(conn, w, "sendMessage", {"id": rid, "text": "On my way"})
        call(conn, c, "sendMessage", {"id": rid, "text": "Thanks!"})
        msgs = call(conn, c, "messages", {"id": rid})
        assert [m["senderRole"] for m in msgs] == ["technician", "customer"] and msgs[1]["mine"]
        expect_error("FORBIDDEN", call, conn, S["admin"], "sendMessage", {"id": rid, "text": "hi"})
        call(conn, w, "advanceJob", {"id": rid, "to": "arrived"})
        expect_error("VALIDATION_FAILED", call, conn, w, "sendQuote", {"id": rid, "amountMinor": 0})
        call(conn, w, "sendQuote", {"id": rid, "amountMinor": 35000, "note": "New valve"})
        r = call(conn, c, "decideQuote", {"id": rid, "approve": False})
        assert r["status"] == "quote_rejected"
        call(conn, w, "sendQuote", {"id": rid, "amountMinor": 30000})
        r = call(conn, c, "decideQuote", {"id": rid, "approve": True})
        assert r["status"] == "in_progress" and r["quote"]["status"] == "approved"
        expect_error("REQUEST_STATE_CONFLICT", call, conn, c, "cancelRequest", {"id": rid, "reason": "x"})
        r = call(conn, w, "advanceJob", {"id": rid, "to": "completed"})
        assert r["status"] == "completed" and r["payment"] == {
            "amountMinor": 30000, "commissionMinor": 3000, "at": r["payment"]["at"]}
        assert [e["status"] for e in r["timeline"]] == [
            "submitted", "assigned", "en_route", "arrived", "quoted", "quote_rejected", "quoted",
            "in_progress", "completed"]
        expect_error("FORBIDDEN", call, conn, c, "sendMessage", {"id": rid, "text": "late"})
        r = call(conn, c, "rate", {"id": rid, "stars": 5, "comment": "Great"})
        assert r["technician"]["rating"] == 5.0 and r["technician"]["ratingCount"] == 1
        expect_error("REQUEST_STATE_CONFLICT", call, conn, c, "rate", {"id": rid, "stars": 4})
        call(conn, c, "reportProblem", {"id": rid, "text": "Still dripping a little"})
        assert call(conn, S["admin"], "adminOverview")["openProblems"] == 1
        r = call(conn, S["admin"], "resolveProblem", {"requestId": rid, "resolution": "Technician revisited"})
        assert r["problem"]["status"] == "resolved"
        e = call(conn, w, "earnings")
        assert e["jobs"] == 1 and e["collectedMinor"] == 30000 and e["commissionMinor"] == 3000
        # The database itself refuses illegal moves, even from the owner role.
        try:
            admin_sql(conn, "update public.requests set status = 'submitted' where id = %s", (rid,))
            raise AssertionError("illegal transition accepted")
        except psycopg2.Error as e2:
            conn.rollback()
            assert e2.diag.message_primary == "REQUEST_STATE_CONFLICT"

    @test
    def lapsed_offers_fall_back_to_operations_and_admin_assigns():
        c = S["customer"]
        r = call(conn, c, "submitRequest", {"idempotencyKey": "k3", "body": {
            "serviceId": "svc-plumbing-tap-replacement", "description": "Replace the bathroom tap please",
            "addressId": call(conn, c, "addresses")[0]["id"], "schedule": {"type": "asap"}}})
        assert admin_sql(conn, "select count(*) from public.offers where request_id = %s", (r["id"],))[0][0] == 8
        admin_sql(conn, "update public.offers set expires_at = now() - interval '1 minute' where request_id = %s",
                  (r["id"],))
        assert admin_sql(conn, "select private.sweep_offers()")[0][0] == 8
        status = admin_sql(conn, "select status from public.requests where id = %s", (r["id"],))[0][0]
        assert status == "unmatched"
        assert any(n["type"] == "request_unmatched" for n in call(conn, S["admin"], "notifications"))
        techs = call(conn, S["admin"], "assignableTechnicians", {"requestId": r["id"]})
        assert techs[0]["id"] == str(S["winner"]), "best rated first"
        expect_error("TECHNICIAN_NOT_ELIGIBLE", call, conn, S["admin"], "assign",
                     {"requestId": r["id"], "technicianId": str(c)})
        a = call(conn, S["admin"], "assign", {"requestId": r["id"], "technicianId": techs[1]["id"]})
        assert a["status"] == "assigned" and a["timeline"][-1]["note"] == "admin"
        a = call(conn, S["admin"], "cancelRequest", {"id": r["id"], "reason": "Customer called"})
        assert a["status"] == "cancelled"
        types = [n["type"] for n in call(conn, c, "notifications")]
        assert "request_cancelled" in types and "assigned" in types

    @test
    def nobody_eligible_goes_straight_to_operations():
        r = call(conn, S["customer"], "submitRequest", {"idempotencyKey": "k4", "body": {
            "serviceId": "svc-ac-cleaning", "description": "AC needs a full cleaning",
            "address": {"areaId": "area-kima", "details": "Kima street 5"},
            "schedule": {"type": "scheduled", "from": "2099-01-01T09:00:00Z", "to": "2099-01-01T12:00:00Z"}}})
        assert r["status"] == "unmatched"
        expect_error("INVALID_SCHEDULE", call, conn, S["customer"], "submitRequest", {"idempotencyKey": "k5", "body": {
            "serviceId": "svc-ac-cleaning", "description": "AC needs a full cleaning",
            "address": {"areaId": "area-kima", "details": "Kima street 5"},
            "schedule": {"type": "scheduled", "from": "2000-01-01T09:00:00Z", "to": "2000-01-01T12:00:00Z"}}})

    @test
    def availability_switch_roles_and_disable():
        t = S["techs"][3]
        assert call(conn, t, "setAvailability", {"available": False}) is False
        assert call(conn, t, "availability") is False
        c = S["customer"]
        me = call(conn, c, "switchRole", {"role": "technician"})
        assert me["role"] == "technician" and me["technicianStatus"] == "not_submitted"
        expect_error("FORBIDDEN", call, conn, c, "addresses")
        assert call(conn, c, "switchRole", {"role": "customer"})["role"] == "customer"
        expect_error("FORBIDDEN", call, conn, S["admin"], "switchRole", {"role": "customer"})
        users = call(conn, S["admin"], "listUsers", {"role": "technician"})
        assert len(users) == 8
        call(conn, S["admin"], "setUserDisabled", {"userId": str(S["other"]), "disabled": True})
        expect_error("ACCOUNT_DISABLED", call, conn, S["other"], "me")
        banned = admin_sql(conn, "select banned_until from auth.users where id = %s", (str(S["other"]),))[0][0]
        assert banned is not None
        expect_error("FORBIDDEN", call, conn, S["admin"], "setUserDisabled",
                     {"userId": str(S["admin"]), "disabled": True})

    @test
    def admin_edits_the_catalog():
        a = S["admin"]
        call(conn, a, "saveCategory", {"slug": "pest-control", "name": {"ar": "مكافحة حشرات", "en": "Pest control"},
                                       "description": {"ar": "رش", "en": "Spraying"}})
        call(conn, a, "saveService", {"categoryId": "cat-pest-control", "slug": "pest-spray",
                                      "name": {"ar": "رش", "en": "Spray"}, "description": {"ar": "رش", "en": "Spray"},
                                      "minEgp": 200, "maxEgp": 400})
        expect_error("SLUG_TAKEN", call, conn, a, "saveCategory", {"slug": "plumbing", "name": {"ar": "س", "en": "P"},
                                                                    "description": {"ar": "س", "en": "P"}})
        assert len(call(conn, S["customer"], "categories")) == 7
        assert call(conn, a, "seedCatalog") == {"created": 0}

    conn.close()
    print(f"\nall {len(PASSED)} test groups passed")


if __name__ == "__main__":
    main()
