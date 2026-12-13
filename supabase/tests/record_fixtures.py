"""Records real `public.api` responses (from the migrations, on a local Postgres) as JSON for the
Flutter contract test (mobile/test/unit/server_contract_test.dart parses them with the app's
own models, so a change on either side that breaks the contract fails there).

    PGHOST=localhost PGUSER=postgres python3 supabase/tests/record_fixtures.py
"""
import json
import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
from api_test import admin_sql, call, connect, setup_database, sign_up, upload  # noqa: E402

OUT = pathlib.Path(__file__).resolve().parents[2] / "mobile" / "test" / "fixtures" / "api"


def save(name, value):
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / f"{name}.json").write_text(json.dumps(value, indent=2, ensure_ascii=False) + "\n")


def approved_tech(conn, admin, email, phone, name):
    t = sign_up(conn, email, name, phone, role="technician")
    call(conn, t, "submitApplication", {"body": {
        "fullName": name, "specialtyCategoryIds": ["cat-plumbing"],
        "serviceAreaIds": ["area-aswan-city-centre"], "documents": []}})
    call(conn, admin, "decideApplication", {"id": str(t), "action": "approve"})
    return t


def submission(**extra):
    body = {"serviceId": "svc-plumbing-leak-repair", "description": "Kitchen tap leaking under the sink",
            "schedule": {"type": "asap"},
            "address": {"areaId": "area-aswan-city-centre", "details": "Building 4, second floor"}}
    body.update(extra)
    return body


def main():
    setup_database()
    conn = connect()
    cust = sign_up(conn, "customer@example.com", "Customer", "01011111111")
    admin = sign_up(conn, "admin@example.com", "Admin", "01022222222", app_meta={"role": "admin"})
    tech = approved_tech(conn, admin, "tech@example.com", "01233333333", "Tech One")
    tech2 = approved_tech(conn, admin, "tech2@example.com", "01244444444", "Tech Two")
    photo = upload(conn, cust)
    call(conn, cust, "registerMedia", {"id": str(photo), "purpose": "request_photo"})
    d = call(conn, cust, "submitRequest", {"idempotencyKey": "f1", "body": submission(
        photoIds=[str(photo)], saveAddress=True,
        address={"areaId": "area-aswan-city-centre", "details": "Building 4, second floor",
                 "landmark": "Near the mosque", "latitude": 24.0889, "longitude": 32.8998})})
    save("categories", call(conn, cust, "categories"))
    save("category", call(conn, cust, "category", {"slug": "plumbing"}))
    save("service", call(conn, cust, "service", {"slug": "plumbing-leak-repair"}))
    save("request_options", call(conn, cust, "requestOptions"))
    save("request_detail_customer", d)
    save("request_page", call(conn, cust, "listRequests"))
    offers = call(conn, tech, "offers")
    save("offers", offers)
    save("request_detail_offered_technician", call(conn, tech, "getRequest", {"id": d["id"]}))
    save("request_detail_assigned_technician",
         call(conn, tech, "respondToOffer", {"offerId": offers[0]["offer"]["id"], "accept": True}))
    save("jobs", call(conn, tech, "jobs", {"active": True}))
    call(conn, tech, "advanceJob", {"id": d["id"], "to": "en_route"})
    call(conn, tech, "advanceJob", {"id": d["id"], "to": "arrived"})
    save("request_detail_quoted",
         call(conn, tech, "sendQuote", {"id": d["id"], "amountMinor": 25000, "note": "parts included"}))
    call(conn, cust, "decideQuote", {"id": d["id"], "approve": True})
    call(conn, cust, "sendMessage", {"id": d["id"], "text": "Please call when you arrive"})
    save("messages", call(conn, tech, "messages", {"id": d["id"]}))
    save("request_detail_completed", call(conn, tech, "advanceJob", {"id": d["id"], "to": "completed"}))
    call(conn, cust, "rate", {"id": d["id"], "stars": 5, "comment": "great"})
    save("request_detail_rated", call(conn, cust, "getRequest", {"id": d["id"]}))
    save("request_detail_problem",
         call(conn, cust, "reportProblem", {"id": d["id"], "text": "The leak came back after a day"}))
    save("earnings", call(conn, tech, "earnings"))
    save("notifications", call(conn, cust, "notifications"))
    save("addresses", call(conn, cust, "addresses"))
    save("me_customer", call(conn, cust, "me"))
    save("areas", call(conn, cust, "areas"))
    newtech = sign_up(conn, "newtech@example.com", "New Tech", "01255555555", role="technician")
    call(conn, newtech, "submitApplication", {"body": {
        "fullName": "New Tech", "yearsOfExperience": 4, "bio": "Plumber",
        "specialtyCategoryIds": ["cat-plumbing"], "serviceAreaIds": ["area-aswan-city-centre"],
        "documents": []}})
    save("own_application", call(conn, newtech, "ownApplication"))
    save("applications_pending", call(conn, admin, "listApplications", {"status": "pending_review"}))
    save("application_review", call(conn, admin, "getApplication", {"id": str(newtech)}))
    save("admin_overview", call(conn, admin, "adminOverview"))
    save("admin_requests", call(conn, admin, "adminRequests", {"statuses": []}))
    d2 = call(conn, cust, "submitRequest", {"idempotencyKey": "f2", "body": submission()})
    tech2_offer = admin_sql(conn, "select id::text from public.offers where request_id = %s and technician_id = %s",
                            (d2["id"], str(tech2)))[0][0]
    call(conn, tech2, "respondToOffer", {"offerId": tech2_offer, "accept": False})
    save("assignable", call(conn, admin, "assignableTechnicians", {"requestId": d2["id"]}))
    conn.close()
    print("fixtures written to", OUT)


if __name__ == "__main__":
    main()
