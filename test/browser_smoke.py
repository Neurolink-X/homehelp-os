"""Browser E2E with deterministic HTTP fixtures; live database QA is separate."""
import json
import os
import socket
import unittest
from http.server import ThreadingHTTPServer, SimpleHTTPRequestHandler
from threading import Thread
from concurrent.futures import ThreadPoolExecutor
from urllib.request import urlopen
from pathlib import Path
from functools import partial
from playwright.sync_api import sync_playwright

class StaticHandler(SimpleHTTPRequestHandler):
    def do_GET(self):
        if getattr(self.server, "disconnect_path", None) == self.path:
            # A service worker has its own network context. Simulate a real
            # transport failure rather than only setting the page offline.
            self.close_connection = True
            try:
                self.connection.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            self.connection.close()
            return
        super().do_GET()

class Smoke(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server=ThreadingHTTPServer(("127.0.0.1",0),partial(StaticHandler,directory="dist"))
        Thread(target=cls.server.serve_forever,daemon=True).start()
        cls.url=f"http://127.0.0.1:{cls.server.server_port}"
        cls.pw=sync_playwright().start()
        cls.browser=cls.pw.chromium.launch(headless=True,args=["--no-sandbox"])

    @classmethod
    def tearDownClass(cls):
        cls.browser.close()
        cls.pw.stop()
        cls.server.shutdown()
        cls.server.server_close()

    def setup_page(self,role=None,width=390,service_workers="block"):
        context=self.browser.new_context(viewport={"width":width,"height":844},service_workers=service_workers)
        self.addCleanup(context.close)
        page=context.new_page()
        errors=[]
        page.on("pageerror",lambda e: errors.append(str(e)))
        self.addCleanup(lambda: self.assertEqual(errors,[]))
        self.session={"access_token":"fixture-token","refresh_token":"fixture-refresh","expires_at":4102444800,"user":{"id":"00000000-0000-0000-0000-000000000001","app_metadata":{"role":role or "customer"}}}
        state={"bookings":[],"operations":[],"auth":[],"role":role or "customer","price_requests":[],"support":[]}
        def route(r):
            url=r.request.url
            method=r.request.method
            headers={"Access-Control-Allow-Origin":"*","Access-Control-Allow-Headers":"*","Access-Control-Allow-Methods":"GET,POST,PUT,OPTIONS","Content-Type":"application/json"}
            if method=="OPTIONS":
                r.fulfill(status=200,headers=headers,body="")
                return
            payload=[]
            if "/auth/v1/" in url:
                state["auth"].append({"url":url,"method":method,"body":r.request.post_data_json if method in ("POST","PUT") and r.request.post_data else None})
                if "/auth/v1/settings" in url: payload={"external":{"google":state.get("google",False)}}
                elif "/auth/v1/token" in url or "/auth/v1/verify" in url: payload=dict(self.session,user=dict(self.session["user"],app_metadata={"role":state["role"]}))
                elif "/auth/v1/user" in url: payload=dict(self.session["user"],app_metadata={"role":state["role"]})
                else: payload={}
            elif "/storage/v1/object/homehelp-kyc/" in url and method=="POST":
                state["kyc_uploaded"]=True
                state["kyc_path"]=url.split("/homehelp-kyc/",1)[1]
                payload={"Key":"homehelp-kyc/"+state["kyc_path"]}
            elif "/rpc/homehelp_customer_payment" in url:
                req=r.request.post_data_json
                action=req["action"]
                data=req.get("payload",{})
                if action=="details":
                    payment_state=state.get("collection_state","unpaid")
                    payload={"amount_paise":12000,"state":payment_state,"reference":state.get("collection_reference"),"recipient":"QA Merchant","upi_id":"qa@example","qr_rows":["1fffff"]*21} if payment_state=="unpaid" else {"amount_paise":12000,"state":payment_state,"reference":state.get("collection_reference")}
                elif action=="submit":
                    state["collection_state"]="submitted"
                    state["collection_reference"]=data["reference"]
                    payload={"ok":True}
                elif action=="list":
                    payload=[{"id":"b1","full_name":"QA Customer","total_paise":12000,"service_slug":"hourly-help","state":state.get("collection_state","submitted"),"reference":"QATEST000123"}]
                elif action in ("review","record_cash"):
                    state["collection_state"]=data.get("decision","verified")
                    payload={"ok":True}
            elif "/rpc/homehelp_partner_control" in url:
                req=r.request.post_data_json
                action=req["action"]
                data=req.get("payload",{})
                if action=="my_status":
                    payload={"suspended":False,"documents":[{"path":state["kyc_path"],"decision":"pending","created_at":"2026-12-05T03:00:00Z"}] if state.get("kyc_uploaded") else [],"payments":[{"booking_id":"b1","due_paise":7000,"paid_at":None}] if role=="professional" else [],"events":[] if state.get("notice_read") else [{"id":1,"message":"Your professional application is approved." if role=="professional" else "Application received.","kind":"application","read_at":None}]}
                elif action=="read_notice":
                    state["notice_read"]=True
                    payload={"ok":True}
                elif action=="workers":
                    payload=[{"user_id":"w1","full_name":"QA Professional","city":"QA City","status":"rejected" if state.get("suspended") else "approved","hold_reason":"QA hold" if state.get("suspended") else None}]
                elif action=="suspend":
                    state["suspended"]=True
                    payload={"ok":True}
                elif action=="reinstate":
                    state["suspended"]=False
                    payload={"ok":True}
                elif action=="settlements":
                    payload=[{"booking_id":"b1","full_name":"QA Professional","due_paise":7000,"paid_at":"2026-12-05T03:00:00Z" if state.get("settled") else None,"reference":"QA-12345"}]
                elif action=="record_payment":
                    state["settled"]=data["confirmed"]
                    payload={"ok":True}
            elif "/rpc/homehelp_push_registration" in url:
                payload={}
            elif "/rpc/homehelp_launch_desk" in url:
                req=r.request.post_data_json
                if req["action"]=="inquiries": payload=[]
                else: payload={"ok":True}
            elif "/rpc/homehelp_operations_plus" in url:
                req=r.request.post_data_json
                action=req["action"]
                data=req.get("payload",{})
                if action=="orders":
                    payload=[{"id":"b1","customer_id":"c1","email":"qa@example.com","phone":None,"address":"Fictional QA address","service_slug":"hourly-help","status":"requested","review_state":state.get("review_state","automatic"),"worker_accepted":False,"starts_at":"2027-01-01T10:00:00Z","total_paise":12000,"minutes":60,"city":"QA City","pincode":"999998"}]
                elif action=="review_order":
                    state["review_state"]=data["state"]
                    payload={"ok":True}
                elif action=="eligible_workers":
                    payload=[{"user_id":"w1","full_name":"QA Professional","phone":"9876543210"}]
                elif action=="staff_assign":
                    state["staff_assigned"]=data
                    payload={"ok":True}
                elif action=="professional_directory":
                    payload=[{"id":"w1","full_name":"QA Professional","email":"worker@example.com","phone":"9876543210","city":"QA City","status":"approved"}]
                elif action=="my_contact":
                    payload=state.get("contact",{"full_name":"QA Customer","phone":"9876543210","address":"Fictional QA address"})
                elif action=="save_contact":
                    state["contact"]=data
                    payload={"ok":True}
                elif action=="customer_directory":
                    payload=[{"id":"c1","email":"qa@example.com","created_at":"2026-12-05T03:00:00Z","email_confirmed_at":"2026-12-05T03:00:00Z","bookings":1}]
                elif action=="customer_details":
                    payload={"addresses":[{"label":"Home","address":"Fictional QA address"}],"bookings":[]}
                elif action=="hubs":
                    payload=state.get("hubs",[])
                elif action=="save_hub":
                    state["hubs"]=[dict(data,id="h1",city="QA City",pincode="999998",members=0)]
                    payload={"ok":True}
                elif action=="performance":
                    payload=[{"user_id":"w1","full_name":"QA Professional","city":"QA City","completed":2,"rating":5,"incentives_paise":0}]
                elif action=="award_incentive":
                    state["incentive"]=data
                    payload={"ok":True}
                elif action=="my_summary":
                    payload={"completed":2,"reviews":1,"rating":5,"incentives_paise":5000,"hub":{"name":"QA Hub","city":"QA City","pincode":"999998","active":True},"incentives":[]}
            elif "/rpc/homehelp_booking_sync" in url:
                req=r.request.post_data_json
                action=req.get("action")
                if action=="customer":
                    payload=[dict(x,status="worker_accepted" if x.get("status")=="assigned" else x.get("status"),city="QA City",pincode="999998") for x in state["bookings"]]
                elif action=="worker":
                    payload=state.get("worker_visits",[])
                elif action=="location":
                    payload=state.get("work_location",{})
                elif action=="save_location":
                    state["work_location"]=req["payload"]
                    payload={"ok":True}
                elif action=="admin":
                    payload={"requested":2,"pending_offers":1,"confirmed":1,"in_progress":0,"declined_today":1,"expired_today":0,"offers":[{"id":"offer1","booking_id":"b1","state":"declined","service_slug":"hourly-help","booking_status":"requested","city":"QA City","pincode":"999998","full_name":"QA Professional","method":"same_pin","expires_at":"2027-01-01T10:00:00Z"}]}
            elif "/rpc/homehelp_worker_offer" in url:
                action=r.request.post_data_json.get("action")
                if action=="customer_list":
                    payload=[dict(x,status="worker_accepted" if x.get("status")=="assigned" else x.get("status")) for x in state["bookings"]]
                elif action=="list" and role=="professional" and not state.get("offer_declined") and not state.get("offer_accepted"):
                    payload=[{"id":"offer1","service_slug":"hourly-help","minutes":60,"starts_at":"2027-01-01T10:00:00Z","task_slugs":[],"city":"QA City","pincode":"999998","expires_at":"2027-01-01T09:00:00Z","earning_paise":7000}]
                elif action=="decline":
                    state["offer_declined"]=True
                    payload={"ok":True}
                elif action=="accept":
                    state["offer_accepted"]=True
                    state["worker_visits"]=[{"id":"b1","service_slug":"hourly-help","starts_at":"2027-01-01T10:00:00Z","minutes":60,"status":"assigned","accepted":True,"city":"QA City","pincode":"999998","address":"Fictional QA address","worker_earning_paise":7000}]
                    payload={"ok":True}
                elif action=="release":
                    state["worker_visits"]=[]
                    state["released"]=True
                    payload={"ok":True}
                else: payload=[]
            elif "/rpc/homehelp_locality_dispatch" in url:
                action=r.request.post_data_json.get("action")
                payload={"zones":[],"workers":[],"distances":[]} if action=="config" else [] if action in ("recovery","history") else {"ok":True}
            elif "/rpc/homehelp_enterprise" in url:
                action=r.request.post_data_json.get("action")
                if action=="services": payload=[{"slug":"hourly-help","name":"Hourly help","active":True}]
                elif action=="overview": payload={"requested":2,"active":1,"completed":3,"pending_workers":1,"approved_workers":1,"open_tickets":0,"open_incidents":0,"enabled_zones":1}
                elif action=="health": payload={"database":"reachable","dispatch_job":{"active":True,"last_status":"succeeded"},"failed_runs_24h":0,"old_requests":0,"client_errors_24h":0}
                elif action=="my_permissions": payload=["finance_read"]
                elif action=="finance_report": payload=[{"report_date":"2026-12-04","visits":1,"gross":15000,"earnings":10000,"expenses":1000,"referral_rewards":0,"contribution":4000}]
                elif action=="finance": payload={"gross":15000,"earnings":10000,"expenses":1000,"records":[]}
                elif action=="coupon_quote": payload={"discount_paise":2000}
                elif action=="referral_summary": payload={"active":True,"code":"A"*32,"invited":0,"qualified":0,"reward_paise":0,"claimed":False}
                else: payload=[]
            elif "/rpc/homehelp_set_tariff" in url: payload=None
            elif "/rpc/homehelp_operation" in url:
                state["operations"].append(r.request.post_data_json)
                payload={"ok":True}
            elif "/rest/v1/services" in url:
                with open("src/catalog.js") as f:
                    payload=[dict(x,active=True,image_slug=x["slug"]) for x in json.loads(f.read().split("=",1)[1].strip().rstrip(";"))]
                if role=="catalog-qa": payload.append({"slug":"custom-test","name":"Custom household service","category":"Other","description":"Original standalone service","active":True,"image_slug":"bathroom"})
            elif "/rest/v1/service_prices" in url:
                state["price_requests"].append(url)
                if state.get("price_error"):
                    r.fulfill(status=503,headers=headers,body=json.dumps({"message":"Temporary test failure"}))
                    return
                payload=[] if state.get("no_prices") else [{"zone_id":"z1","service_slug":"hourly-help","minutes":60,"price_paise":12000,"enabled":True},{"zone_id":"z1","service_slug":"bathroom","minutes":60,"price_paise":15000,"enabled":True}]
                if role=="catalog-qa" and not state.get("no_prices"): payload.append({"zone_id":"z1","service_slug":"custom-test","minutes":60,"price_paise":20000,"enabled":True})
            elif "/rest/v1/peak_prices" in url:
                state["price_requests"].append(url)
            elif "/rpc/homehelp_save_address" in url:
                data=r.request.post_data_json
                active=data["p_pin"]=="999998" and not state.get("no_zones")
                saved={"id":data["p_id"],"label":data["p_label"],"address":data["p_address"],"city":data["p_city"],"pincode":data["p_pin"],"zone_id":"z1" if active else None}
                rows=state.setdefault("addresses",[])
                rows[:]=[a for a in rows if a["id"]!=saved["id"]]+[saved]
                if data["p_default"]:
                    state["preferences"]=[{"default_address_id":saved["id"],"preferred_mode":"instant","preferred_minutes":60}]
                payload=dict(saved,enabled=active)
            elif "/rpc/homehelp_workspace" in url:
                req=r.request.post_data_json
                data=req.get("payload",{})
                if req["action"]=="save_address":
                    saved=dict(data,id=data.get("id") or "address-new")
                    state.setdefault("addresses",[]).append(saved)
                    payload={"ok":True,"id":saved["id"]}
                elif req["action"]=="save_preferences":
                    state["preferences"]=[{"default_address_id":data.get("id"),"preferred_mode":data["mode"],"preferred_minutes":int(data["minutes"])}]
                    payload={"ok":True,"id":data.get("id")}
                else:
                    payload={"ok":True}
            elif "/rest/v1/customer_addresses" in url and role=="customer":
                payload=state.get("addresses",[{"id":"address1","label":"Home","zone_id":"z1","address":"Fictional saved address for QA"}])
            elif "/rest/v1/customer_preferences" in url and role=="customer":
                payload=state.get("preferences",[{"default_address_id":"address1","preferred_mode":"scheduled","preferred_minutes":60}])
            elif "/rest/v1/public_service_ratings" in url: payload=state.get("service_ratings",[])
            elif "/rpc/homehelp_review_publication" in url:
                payload=state.get("moderated_reviews",[])
            elif "/rest/v1/booking_reviews" in url:
                payload=state.get("private_reviews",[])
            elif "/rest/v1/public_testimonials" in url: payload=state.get("testimonials",[])
            elif "/rest/v1/zones" in url:
                if state.get("no_zones"): payload=[]
                elif state.get("only_scoped_zone") and "pincode=eq." not in url: payload=[]
                else: payload=[{"id":"z1","city":"QA City","pincode":"999998","enabled":True}]
            elif "/rest/v1/bookings" in url:
                if method=="POST":
                    body=r.request.post_data_json
                    if state.get("booking_failure")=="empty_receipt":
                        r.fulfill(status=200,headers=headers,body="[]")
                        return
                    state["bookings"].append(dict(body,id="b1",status="requested",total_paise=12000))
                payload=state.get("recurring_plans",[]) if "mode=eq.recurring" in url else state.get("recurring_children",[]) if "series_id=eq." in url else state["bookings"]
            elif "/rest/v1/locality_requests" in url:
                items=state.setdefault("localities",[])
                if method=="POST":
                    data=r.request.post_data_json
                    items.append(dict(data,id="area-"+str(len(items)+1),created_at="2026-12-05T03:00:00Z"))
                payload=[x for x in items if "pincode=eq." not in url or ("pincode=eq."+x["pincode"]) in url]
            elif "/rest/v1/support_tickets" in url:
                if method=="POST":
                    state["support"].append(dict(r.request.post_data_json,id="ticket1",status="open",created_at="2026-12-05T03:00:00Z"))
                payload=state["support"]
            elif "/rpc/homehelp_workforce" in url:
                req=r.request.post_data_json
                action=req.get("action")
                data=req.get("payload",{})
                reports=state.setdefault("safety_reports",[])
                if action=="report_safety":
                    if not any(x["id"]==data["request_id"] for x in reports):
                        reports.append({"id":data["request_id"],"title":"Professional safety: "+data["kind"],"status":"open","created_at":"2026-12-05T03:00:00Z"})
                    payload={"id":data["request_id"]}
                elif action=="my_incidents": payload=reports
                elif action=="directory": payload=[{"id":"w1","user_id":"00000000-0000-0000-0000-000000000002","full_name":"QA Professional","city":"QA City","status":"approved","kyc_verified":True,"training_verified":True}]
                elif action=="plan_shift":
                    state["planned_shift"]=data
                    payload={"ok":True}
            elif "/rpc/homehelp_recruitment" in url:
                action=r.request.post_data_json.get("action")
                invitations=state.setdefault("invitations",[])
                if action=="create":
                    invitations.append(dict(r.request.post_data_json["payload"],id="11111111-1111-4111-8111-111111111111",status="open"))
                    payload={"id":invitations[-1]["id"]}
                elif action=="list": payload=invitations
                elif action=="revoke":
                    for invite in invitations: invite["status"]="revoked"
                    payload={"ok":True}
                elif action=="submit":
                    state["applications"]=[dict(r.request.post_data_json["payload"],id="w1",status="pending")]
                    payload={"id":"w1"}
            elif "/rest/v1/worker_applications" in url:
                if method=="POST":
                    state["applications"]=[dict(r.request.post_data_json,id="w1",status="pending")]
                payload=state.get("applications", [{"id":"w1","full_name":"QA Professional","city":"QA City","skills":"Household help","status":"approved" if role=="professional" else "pending","verified_skills":[]}] if role in ("admin","super_admin","professional") else [])
            r.fulfill(status=200,headers=headers,body=json.dumps(payload))
        context.route("https://sapwfzxaflwpxliwixxn.supabase.co/**",route)
        if role:
            context.add_init_script("sessionStorage.setItem('homehelp-session',"+json.dumps(json.dumps(self.session))+")")
        return page,state

    def open_location(self,page):
        if not page.locator("#locality-pin").is_visible():
            page.locator("#app-location").click()
            page.locator("#locality-pin").wait_for()

    def test_brand_lockup_responsive(self):
        for width in (320,390,1440):
            page,state=self.setup_page(width=width)
            page.goto(self.url+"/account/")
            for selector in ("header .brand-lockup","footer .brand-lockup","#login .brand-lockup"):
                brand=page.locator(selector)
                self.assertEqual(brand.locator(".brand-word").inner_text(),"HomeHelp")
                brand.locator("img").evaluate("(img)=>img.decode()")
                self.assertGreater(brand.locator("img").bounding_box()["width"],0)
            self.assertTrue(page.evaluate("document.documentElement.scrollWidth<=innerWidth+1"))

    def test_auth_registration_and_recovery(self):
        page,state=self.setup_page()
        page.goto(self.url+"/account/")
        page.locator("#auth-toggle").click()
        page.locator("#login input[name=email]").fill("qa@example.test")
        page.locator("#login input[name=password]").fill("Test1234")
        self.assertTrue(page.locator("#password-hint").is_visible())
        self.assertFalse(page.locator("#auth-recovery").is_visible())
        page.locator("#login input[name=confirm_password]").fill("different-password")
        page.locator("#auth-submit").click()
        page.get_by_text("make sure both passwords match",exact=False).wait_for()
        self.assertEqual([x for x in state["auth"] if x["method"]!="GET"],[])
        page.locator("#login input[name=confirm_password]").fill("Test1234")
        page.locator("#auth-submit").click()
        page.get_by_text("If your account needs verification",exact=False).wait_for()
        signup=state["auth"][-1]
        self.assertIn("/auth/v1/signup",signup["url"])
        self.assertEqual(set(signup["body"]),{"email","password"})
        self.assertEqual(signup["body"]["password"],"Test1234")
        self.assertIn("homehelp-os.vercel.app",signup["url"])
        page.locator("#auth-forgot").click()
        page.get_by_text("If your account exists",exact=False).wait_for()
        self.assertIn("/auth/v1/recover",state["auth"][-1]["url"])
        page.goto(self.url+"/account/?auth=reset#token_hash=fixture-token-hash")
        page.locator("#auth-verify input[name=password]").fill("New12345")
        page.locator("#auth-verify input[name=confirm]").fill("New12345")
        self.assertNotIn("token_hash",page.url)
        page.locator("#auth-verify button").click()
        page.get_by_text("Password updated.",exact=False).wait_for()
        self.assertTrue(any(x["body"]=={"type":"recovery","token_hash":"fixture-token-hash"} for x in state["auth"]))
        self.assertTrue(any(x["method"]=="PUT" and x["body"]=={"password":"New12345"} for x in state["auth"]))
        self.assertTrue(any("scope=global" in x["url"] for x in state["auth"]))

    def test_google_provider_visibility(self):
        page,state=self.setup_page()
        state["google"]=True
        page.goto(self.url+"/account/")
        page.get_by_role("button",name="Continue with Google").wait_for()
        self.assertTrue(page.get_by_text("or continue with email",exact=True).is_visible())
        page.goto(self.url+"/professionals/")
        page.get_by_role("button",name="Continue with Google").wait_for()
        page.goto(self.url+"/super-admin/")
        self.assertEqual(page.locator("#auth-google").count(),0)
        page2,state2=self.setup_page()
        page2.goto(self.url+"/account/")
        page2.locator("#login").wait_for()
        self.assertFalse(page2.locator("#auth-google").is_visible())
        self.assertFalse(page2.locator("#google-auth-section").is_visible())

    def test_staff_registration_and_role_revocation(self):
        page,_=self.setup_page()
        page.goto(self.url+"/super-admin/")
        page.locator("#login").wait_for()
        self.assertEqual(page.locator("#auth-toggle").count(),0)
        self.assertEqual(page.locator("#auth-google").count(),0)
        page2,state=self.setup_page("admin")
        state["role"]="customer"
        page2.goto(self.url+"/admin/")
        page2.get_by_text("Required permission not available.").wait_for()

    def test_mobile_service_pages(self):
        page,_=self.setup_page()
        page.goto(self.url)
        page.locator(".services-grid .service").first.wait_for()
        self.assertEqual(page.locator(".services-grid .service").count(),20)
        self.assertTrue(page.evaluate("document.documentElement.scrollWidth <= innerWidth + 1"))
        links=page.locator(".services-grid .service").evaluate_all("(els)=>els.map(e=>e.href)")
        for link in links:
            page.goto(link)
            page.locator("#add").wait_for()
            self.assertTrue(page.evaluate("document.documentElement.scrollWidth <= innerWidth + 1"),link)

    def test_hourly_cart_retains_visit_and_duration(self):
        page,state=self.setup_page(width=390)
        page.goto(self.url+"/services/hourly-help/")
        self.open_location(page)
        page.locator("#locality-pin").fill("999998")
        self.open_location(page)
        page.locator("#locality-check button").click()
        page.locator("#add").get_by_text("Add to cart").wait_for()
        page.locator("#add").click()
        page.locator("#cart-continue").get_by_text("Continue to checkout").wait_for()
        page.goto(self.url+"/services/bathroom/")
        page.locator("#add").get_by_text("Add to cart").wait_for()
        page.locator("#add").click()
        page.locator("#cart-continue").get_by_text("Continue to checkout").wait_for()
        self.assertEqual(page.evaluate("JSON.parse(sessionStorage.getItem('homehelp-cart'))"),{"service":"hourly-help","minutes":60,"tasks":["bathroom"]})
        page.locator('[data-remove="bathroom"]').click()
        page.locator("#cart-continue").get_by_text("Continue to checkout").wait_for()
        self.assertEqual(page.evaluate("JSON.parse(sessionStorage.getItem('homehelp-cart'))"),{"service":"hourly-help","minutes":60,"tasks":[]})
        self.assertEqual(len(state["bookings"]),0)

    def test_unconfirmed_booking_receipt_retains_draft(self):
        page,state=self.setup_page("customer",390)
        page.goto(self.url+"/book/")
        page.locator("#checkout-pin").fill("999998")
        page.locator("#check-booking-pin").click()
        page.locator("#price").get_by_text("₹120.00",exact=False).wait_for()
        page.locator("#booking textarea[name=address]").fill("Fictional QA address for receipt test")
        page.on("dialog",lambda d:d.accept())
        state["booking_failure"]="empty_receipt"
        page.locator("#submit").click()
        page.locator("#status").get_by_text("Booking receipt could not be confirmed",exact=False).wait_for()
        self.assertEqual(len(state["bookings"]),0)
        self.assertEqual(page.locator("#booking textarea[name=address]").input_value(),"Fictional QA address for receipt test")
        self.assertTrue(page.url.endswith("/book/"))
        state["booking_failure"]=None
        page.locator("#submit").click()
        page.wait_for_url("**/account/?received=*")
        self.assertEqual(len(state["bookings"]),1)

    def test_customer_cart_checkout(self):
        page,state=self.setup_page()
        page.goto(self.url+"/services/hourly-help/")
        self.open_location(page)
        page.locator("#locality-pin").fill("999998")
        self.open_location(page)
        page.locator("#locality-check button").click()
        page.locator("#add").get_by_text("Add to cart").wait_for()
        page.locator("#add").click()
        page.wait_for_url("**/cart/")
        page.get_by_text("Continue to checkout").click()
        page.locator("#login").wait_for()
        page.locator("#login input[name=email]").fill("qa@example.test")
        page.locator("#login input[name=password]").fill("fixture-password")
        page.locator("#login button[value=login]").click()
        page.locator("#login").wait_for(state="detached")
        page.locator("#booking select[name=zone_id]").select_option("z1")
        page.locator("#booking textarea[name=address]").fill("Fictional QA test address")
        page.on("dialog",lambda d:d.accept())
        page.locator("#submit").click()
        page.wait_for_url("**/account/?received=*")
        page.get_by_text("Track request").wait_for()
        self.assertEqual(len(state["bookings"]),1)
        self.assertEqual(state["bookings"][0]["service_slug"],"hourly-help")

    def test_role_controls(self):
        page,state=self.setup_page("admin",1280)
        page.goto(self.url+"/admin/")
        page.locator("[data-tab=workers]").click()
        page.locator("#ops-view [data-app] fieldset input[value=hourly-help]").check()
        page.once("dialog",lambda d:d.accept())
        page.locator("#ops-view [data-review=approve_worker]").click()
        page.wait_for_timeout(300)
        self.assertTrue(any(x["action"]=="approve_worker" and x["payload"]["skills"]==["hourly-help"] for x in state["operations"]))
        page.goto(self.url+"/super-admin/")
        page.get_by_text("Required permission not available.").wait_for()
        page2,_=self.setup_page("super_admin",1280)
        page2.goto(self.url+"/super-admin/")
        page2.locator("[data-tab=pricing]").click()
        page2.locator("#rate-form").wait_for()
        page2.locator("[data-tab=zones]").click()
        page2.locator("#zone-form").wait_for()
        page3,_=self.setup_page("professional")
        page3.goto(self.url+"/worker/")
        page3.locator("#slot-form").wait_for()

    def test_locality_prices_on_service_pages(self):
        page,_=self.setup_page()
        page.goto(self.url+"/services/")
        self.open_location(page)
        page.locator("#locality-pin").fill("999998")
        self.open_location(page)
        page.locator("#locality-check button").click()
        page.locator("[data-service-price=bathroom]").get_by_text("₹150.00").wait_for()
        page.locator('a.service[href="/services/bathroom/"]').click()
        page.locator("#detail-price").get_by_text("₹150.00",exact=False).wait_for()
        self.open_location(page)
        page.locator("#locality-pin").fill("999998")
        self.open_location(page)
        page.locator("#locality-check button").click()
        page.locator("#add").get_by_text("Add to cart").wait_for()
        page.locator("#add").click()
        page.wait_for_url("**/cart/")
        page.locator("#cart-total").get_by_text("₹150.00",exact=False).wait_for()
        page.get_by_text("Continue to checkout").click()
        page.locator("#price").get_by_text("₹150.00").wait_for()
        self.assertTrue(page.locator("#submit").is_disabled())

    def test_saved_checkout_preferences(self):
        page,_=self.setup_page("customer")
        page.goto(self.url+"/book/")
        page.locator("#apply-preferences").click()
        self.assertEqual(page.locator("#booking-zone").input_value(),"z1")
        self.assertEqual(page.locator("#booking textarea[name=address]").input_value(),"Fictional saved address for QA")
        self.assertEqual(page.locator("#mode").input_value(),"scheduled")
        self.assertEqual(page.locator("#minutes").input_value(),"60")
        self.assertTrue(page.locator("#time").is_visible())
        self.assertEqual(page.locator("#price").inner_text(),"Choose visit time")

    def test_enterprise_sidebar_and_finance(self):
        page,_=self.setup_page("super_admin",1280)
        page.goto(self.url+"/super-admin/")
        page.get_by_text("Waiting requests").wait_for()
        page.locator("[data-tab=finance]").click()
        page.get_by_text("Estimated contribution").wait_for()
        page.locator("[data-tab=errors]").click()
        page.get_by_text('Dispatch scheduler').wait_for()
        page.locator("[data-tab=incidents]").click()
        page.locator('[data-form=create_incident]').wait_for()
        page.locator("[data-tab=roles]").click()
        page.get_by_text("Grant admin",exact=False).count()
        small,_=self.setup_page("admin",390)
        small.goto(self.url+"/admin/")
        small.locator("[data-tab=bookings]").wait_for()
        self.assertEqual(small.locator("[data-tab=finance]").count(),0)
        self.assertTrue(small.evaluate("document.documentElement.scrollWidth <= innerWidth + 1"))

    def test_checkout_defers_and_scopes_price_requests(self):
        page,state=self.setup_page("customer")
        # No selected/default address: prices must remain deferred until a zone is chosen.
        state["addresses"]=[]
        state["preferences"]=[]
        page.goto(self.url+"/book/")
        page.locator("#booking-zone").wait_for()
        self.assertEqual(state["price_requests"],[])
        self.assertTrue(page.locator("#submit").is_disabled())
        page.locator("#booking-zone").select_option("z1")
        page.locator("#price").get_by_text("₹120.00",exact=False).wait_for()
        self.assertEqual(len(state["price_requests"]),2)
        self.assertTrue(all("zone_id=eq.z1" in url for url in state["price_requests"]))
        page.locator("#mode").select_option("scheduled")
        page.locator("#mode").select_option("instant")
        self.assertEqual(len(state["price_requests"]),2)
        page.locator("#booking-zone").select_option("")
        self.assertTrue(page.locator("#submit").is_disabled())

    def test_module_preloads_exclude_private_dashboards(self):
        page,_=self.setup_page()
        page.goto(self.url)
        links=page.locator('link[rel="modulepreload"]').evaluate_all("(els)=>els.map(e=>e.getAttribute('href'))")
        self.assertTrue(any(x.endswith("/app.js") for x in links))
        self.assertTrue(any(x.endswith("/api.js") for x in links))
        self.assertFalse(any(x.endswith(("/enterprise.js","/workspace.js","/customer-panels.js")) for x in links))

    def test_coupon_checkout_quote(self):
        page,_=self.setup_page("customer")
        page.goto(self.url+"/book/")
        page.locator("#booking-zone").select_option("z1")
        page.locator("[name=coupon_code]").fill("QA20")
        page.locator("#apply-coupon").click()
        page.get_by_text("Coupon applied.").wait_for()
        self.assertEqual(page.locator("#price").inner_text(),"₹100.00")
        page.locator("#mode").select_option("recurring")
        self.assertFalse(page.locator("#coupon-area").is_visible())

    def test_signed_in_saved_address_sets_service_area(self):
        page,state=self.setup_page("customer",390)
        page.add_init_script("Object.defineProperty(navigator,'standalone',{get:()=>true})")
        page.goto(self.url)
        self.open_location(page)
        page.locator("#location-saved-address").wait_for()
        self.assertIn("Home · QA City · 999998",page.locator("#location-saved-address").inner_text())
        page.locator("#location-saved-address").select_option("999998")
        page.locator(".locality-picker.location-collapsed").wait_for(state="attached")
        self.assertIn("999998",page.locator("#app-location-label").inner_text())
        self.assertNotIn("Fictional saved address",page.locator("main").inner_text())
        page.goto(self.url+"/book/")
        page.locator("#price").get_by_text("₹120.00",exact=False).wait_for()
        self.assertEqual(page.locator("#checkout-pin").input_value(),"999998")
        self.assertEqual(page.locator("#booking-zone").input_value(),"z1")
        page.locator("#booking textarea[name=address]").wait_for()
        self.assertEqual(page.locator("#booking textarea[name=address]").input_value(),"Fictional saved address for QA")
        self.assertEqual(len(state["bookings"]),0)

    def test_optional_location_onboarding_and_required_booking(self):
        page,state=self.setup_page(width=320)
        page.add_init_script("Object.defineProperty(navigator,'standalone',{get:()=>true})")
        page.goto(self.url)
        self.assertFalse(page.locator("#locality-pin").is_visible())
        self.assertTrue(page.locator(".home-quick h1").is_visible())
        self.open_location(page)
        page.locator("#location-skip").wait_for()
        page.locator("#location-skip").click()
        page.locator(".home-area.location-deferred").wait_for(state="attached")
        self.assertFalse(page.locator("#locality-pin").is_visible())
        self.assertFalse(page.locator("#location-resume").is_visible())
        self.assertTrue(page.locator("#app-location").is_visible())
        self.assertTrue(page.locator(".home-quick h1").is_visible())
        self.assertEqual(page.evaluate("sessionStorage.getItem('homehelp-zone')"),None)
        self.assertFalse(page.locator('[data-service-price="hourly-help"]').is_visible())
        page.goto(self.url+"/services/")
        page.locator(".services-grid").first.wait_for()
        page.goto(self.url)
        page.locator(".home-area.location-deferred").wait_for(state="attached")
        page.locator(".quick-book").first.click()
        self.assertTrue(page.locator("#locality-pin").is_visible())
        self.assertTrue(page.locator("#locality-pin").evaluate("(e)=>document.activeElement===e"))
        self.open_location(page)
        page.locator("#locality-pin").fill("208027")
        self.open_location(page)
        page.locator("#locality-check button").click()
        page.locator("#locality-title").get_by_text("Online booking not open here yet").wait_for()
        page.locator("#location-skip").click()
        self.assertFalse(page.locator("#location-resume").is_visible())
        self.assertTrue(page.locator("#app-location").is_visible())
        self.assertFalse(page.locator('[data-quick-add="bathroom"]').is_visible())
        page.locator("#app-location").click()
        self.open_location(page)
        page.locator("#locality-pin").fill("999998")
        self.open_location(page)
        page.locator("#locality-check button").click()
        page.locator(".locality-picker.location-collapsed").wait_for(state="attached")
        self.assertEqual(page.evaluate("sessionStorage.getItem('homehelp-location-deferred')"),None)
        self.assertFalse(page.locator("#location-skip").is_visible())
        page.locator(".quick-book").first.click()
        page.locator("#booking").wait_for()
        self.assertEqual(page.locator("#checkout-pin").input_value(),"999998")
        self.assertFalse(page.locator("#submit").is_enabled())
        self.assertEqual(len(state["bookings"]),0)
        self.assertTrue(page.evaluate("document.documentElement.scrollWidth<=innerWidth+1"))

    def test_installed_opening_address_and_shared_local_prices(self):
        page,state=self.setup_page(width=390)
        page.add_init_script("Object.defineProperty(navigator,'standalone',{get:()=>true})")
        page.goto(self.url)
        self.assertFalse(page.locator(".home-area").is_visible())
        self.assertTrue(page.locator(".home-quick").is_visible())
        self.open_location(page)
        area=page.locator(".home-area")
        self.assertGreaterEqual(area.bounding_box()["y"],page.locator(".home-quick").bounding_box()["y"])
        page.locator(".location-address-entry summary").click()
        page.locator("#location-address-input").fill("Example address with no postal code")
        page.locator("#location-address-use").click()
        page.locator("#locality-feedback").get_by_text("Enter an address with one six-digit PIN",exact=False).wait_for()
        page.locator("#location-address-input").fill("Example street, QA City 999998")
        page.locator("#locality-check button").click()
        page.locator(".locality-picker.location-collapsed").wait_for(state="attached")
        self.assertEqual(page.locator("#location-address-input").input_value(),"")
        self.assertIn("999998",page.locator("#app-location-label").inner_text())
        page.locator('[data-service-price="bathroom"]').get_by_text("₹150.00",exact=False).wait_for()
        page.goto(self.url+"/services/bathroom/")
        page.locator("#detail-price").get_by_text("₹150.00",exact=False).wait_for()
        page.locator("#add").get_by_text("Add to cart").wait_for()
        page.locator("#add").click()
        page.locator("#cart-total").get_by_text("₹150.00",exact=False).wait_for()
        page.locator("#app-location").click()
        self.open_location(page)
        page.locator("#locality-pin").fill("208027")
        self.open_location(page)
        page.locator("#locality-check button").click()
        page.locator("#locality-title").get_by_text("Online booking not open here yet").wait_for()
        self.assertFalse(page.locator("#cart-continue").is_visible())
        page.goto(self.url+"/")
        page.locator("#locality-title").get_by_text("Online booking not open here yet").wait_for()
        self.assertFalse(page.locator('[data-quick-add="bathroom"]').is_visible())
        self.assertEqual(len(state["bookings"]),0)

    def test_web_location_single_entry_and_inline_validation(self):
        page,state=self.setup_page(width=390)
        page.goto(self.url)
        self.assertFalse(page.locator(".home-area").is_visible())
        self.assertTrue(page.locator("#app-location").is_visible())
        self.open_location(page)
        page.locator("#locality-check button").click()
        self.assertIn("Enter a valid six-digit PIN",page.locator("#locality-feedback").inner_text())
        self.assertEqual(page.locator("#locality-pin").get_attribute("aria-invalid"),"true")
        page.locator(".location-address-entry summary").click()
        page.locator("#location-address-input").fill("Example street, QA City 999998")
        page.locator("#locality-check button").click()
        page.locator(".locality-picker.location-collapsed").wait_for(state="attached")
        self.assertEqual(page.locator("#locality-pin").input_value(),"999998")
        self.assertEqual(page.locator("#location-address-input").input_value(),"")
        self.assertFalse(page.locator(".home-area").is_visible())
        self.assertIn("999998",page.locator("#app-location-label").inner_text())
        self.assertEqual(len(state["bookings"]),0)

    def test_remembered_area_is_hint_and_revalidated_after_restart(self):
        page,state=self.setup_page(width=390)
        page.add_init_script("Object.defineProperty(navigator,'standalone',{get:()=>true})")
        page.goto(self.url)
        self.assertFalse(page.locator("#remember-area").is_checked())
        self.open_location(page)
        page.locator("#remember-area").check()
        self.open_location(page)
        page.locator("#locality-pin").fill("999998")
        self.open_location(page)
        page.locator("#locality-check button").click()
        page.locator(".locality-picker.location-collapsed").wait_for(state="attached")
        self.assertEqual(page.evaluate("JSON.parse(localStorage.getItem('homehelp-remembered-area-v1'))"),{"city":"QA City","pin":"999998"})
        page.evaluate("sessionStorage.clear()")
        state["no_zones"]=True
        page.reload()
        page.locator("#locality-title").get_by_text("Online booking not open here yet").wait_for()
        self.assertEqual(page.locator("#locality-pin").input_value(),"999998")
        self.assertFalse(page.locator('[data-quick-add="bathroom"]').is_visible())
        self.assertEqual(page.evaluate("sessionStorage.getItem('homehelp-zone')"),None)
        self.open_location(page)
        page.locator("#remember-area").uncheck()
        self.assertEqual(page.evaluate("localStorage.getItem('homehelp-remembered-area-v1')"),None)

    def test_checkout_area_change_clears_previously_entered_address(self):
        page,state=self.setup_page("customer",390)
        page.goto(self.url+"/book/")
        page.locator("#checkout-pin").fill("999998")
        page.locator("#check-booking-pin").click()
        page.locator("#price").get_by_text("₹120.00",exact=False).wait_for()
        address=page.locator('#booking textarea[name=address]')
        address.fill("Old visit address for this test")
        page.locator("#checkout-city").select_option("Kanpur")
        self.assertEqual(address.input_value(),"")
        self.assertEqual(page.locator("#checkout-pin").input_value(),"")
        self.assertFalse(page.locator("#submit").is_enabled())
        self.assertEqual(len(state["bookings"]),0)

    def test_installed_pwa_customer_shell_and_checkout(self):
        page,state=self.setup_page(width=390)
        page.add_init_script("Object.defineProperty(navigator,'standalone',{get:()=>true})")
        page.goto(self.url)
        page.locator("html.installed-app").wait_for(state="attached")
        nav=page.locator(".app-bottom-nav")
        self.assertEqual(nav.get_by_role("link").count(),4)
        self.assertEqual(nav.locator("[aria-current=page]").inner_text().strip(),"Home")
        self.assertFalse(page.locator(".home-install-row").is_visible())
        self.assertEqual(page.locator(".services-grid").first.evaluate("(el)=>getComputedStyle(el).gridTemplateColumns.split(' ').length"),3)
        page.locator("#app-location").click()
        self.assertTrue(page.locator("#locality-pin").evaluate("(el)=>document.activeElement===el"))
        self.open_location(page)
        page.locator("#locality-pin").fill("999998")
        self.open_location(page)
        page.locator("#locality-check button").click()
        page.locator(".locality-picker.location-collapsed").wait_for(state="attached")
        self.assertIn("999998",page.locator("#app-location-label").inner_text())
        self.assertFalse(page.locator("#locality-pin").is_visible())
        page.locator("#app-location").click()
        self.assertTrue(page.locator("#locality-pin").is_visible())
        page.locator('.services-grid a[href="/services/hourly-help/"]').click()
        page.locator("#add").get_by_text("Add to cart").wait_for()
        page.locator('[data-minutes="60"]').get_by_text("Selected").wait_for()
        self.assertIn("₹120.00",page.locator('[data-minutes="60"]').inner_text())
        page.get_by_role("heading",name="How your visit works").wait_for()
        page.locator("#add").click()
        page.locator("#cart-continue").get_by_text("Continue to checkout").wait_for()
        page.locator('input[name=cart-visit-mode][value=scheduled]').check()
        page.locator("#cart-continue").click()
        page.locator("#mode").wait_for()
        self.assertEqual(page.locator("#mode").input_value(),"scheduled")
        self.assertTrue(page.locator("#time").is_visible())
        page.locator(".app-checkout-scope summary").click()
        self.assertIn("Included:",page.locator("#checkout-scope-copy").inner_text())
        self.assertEqual(page.locator(".app-bottom-nav [aria-current=page] > span").first.inner_text(),"Cart")
        self.assertEqual(page.locator("#app-cart-count").inner_text(),"1")
        self.assertTrue(page.evaluate("document.documentElement.scrollWidth<=innerWidth+1"))
        self.assertEqual(len(state["bookings"]),0)

    def test_installed_quick_add_uses_verified_price(self):
        page,state=self.setup_page(width=390)
        page.add_init_script("Object.defineProperty(navigator,'standalone',{get:()=>true})")
        page.goto(self.url)
        button=page.locator('[data-quick-add="bathroom"]')
        self.assertFalse(button.is_visible())
        self.open_location(page)
        page.locator("#locality-pin").fill("999998")
        self.open_location(page)
        page.locator("#locality-check button").click()
        button.wait_for()
        button.click()
        self.assertEqual(page.locator("#app-cart-count").inner_text(),"1")
        self.assertEqual(button.inner_text(),"✓")
        self.assertEqual(page.evaluate("JSON.parse(sessionStorage.getItem('homehelp-cart')).service"),"bathroom")
        self.assertEqual(len(state["bookings"]),0)
        page.locator("#app-location").click()
        self.open_location(page)
        page.locator("#locality-pin").fill("208027")
        self.open_location(page)
        page.locator("#locality-check button").click()
        page.locator("#locality-title").get_by_text("Online booking not open here yet").wait_for()
        self.assertFalse(button.is_visible())
        self.assertEqual(page.locator("#app-cart-count").inner_text(),"1")

    def test_installed_pwa_unavailable_and_web_separation(self):
        for width in (320,390):
            page,state=self.setup_page(width=width)
            page.add_init_script("Object.defineProperty(navigator,'standalone',{get:()=>true})")
            page.goto(self.url)
            self.open_location(page)
            page.locator("#locality-pin").fill("208027")
            self.open_location(page)
            page.locator("#locality-check button").click()
            page.locator("#locality-title").get_by_text("Online booking not open here yet").wait_for()
            self.assertTrue(page.locator("#locality-demand").is_visible())
            page.locator(".quick-book").first.click()
            page.locator(".inquiry-summary").get_by_text("208027",exact=False).wait_for()
            self.assertIn("assist=1",page.url)
            self.assertTrue(page.evaluate("document.documentElement.scrollWidth<=innerWidth+1"))
            nav=page.locator(".app-bottom-nav").bounding_box()
            self.assertGreaterEqual(nav["y"]+nav["height"],843)
        normal,_=self.setup_page()
        normal.goto(self.url)
        self.assertEqual(normal.locator(".app-bottom-nav").count(),0)
        self.assertTrue(normal.locator(".home-install-row").is_visible())

    def test_home_quick_booking_modes(self):
        page,_=self.setup_page()
        for mode, label in (("instant",None),("scheduled",None),("recurring","Plan visits"),("recurring","Plan regular help")):
            page.goto(self.url)
            self.open_location(page)
            page.locator("#locality-pin").fill("999998")
            self.open_location(page)
            page.locator("#locality-check button").click()
            page.locator(".quick-book[data-location-ready=true]").first.wait_for()
            link=page.locator('a[href="/book/?mode='+mode+'"]')
            if label:
                link=link.filter(has_text=label)
            link.click()
            page.locator("#mode").wait_for()
            self.assertEqual(page.locator("#mode").input_value(),mode)
            self.assertEqual(page.locator("#time").is_visible(),mode!="instant")
            self.assertEqual(page.locator("#repeatLabel").is_visible(),mode=="recurring")

    def test_dynamic_service_details(self):
        page,_=self.setup_page("catalog-qa")
        page.goto(self.url+"/services/?service=custom-test")
        page.get_by_role("heading",name="Custom household service").wait_for()
        self.open_location(page)
        page.locator("#locality-pin").fill("999998")
        self.open_location(page)
        page.locator("#locality-check button").click()
        page.locator("#custom-book").get_by_text("Plan this visit").wait_for()
        page.locator("#custom-book").click()
        page.locator("#service").wait_for()
        self.assertEqual(page.locator("#service").input_value(),"custom-test")
        self.assertEqual(page.locator("#mode").input_value(),"scheduled")

    def test_finance_report(self):
        page,_=self.setup_page("super_admin",1280)
        page.goto(self.url+"/super-admin/")
        page.locator("[data-tab=finance]").click()
        page.locator('[data-form=finance_report] button').click()
        page.locator("#finance-report").get_by_text("Export financial CSV").wait_for()

    def test_scoped_employee(self):
        page,_=self.setup_page("employee",390)
        page.goto(self.url+"/admin/")
        page.get_by_text("Estimated contribution").wait_for()
        self.assertEqual(page.locator("[data-tab=roles]").count(),0)
        self.assertEqual(page.locator("[data-tab=customers]").count(),0)
        self.assertEqual(page.locator("[data-form=expense]").count(),0)
        self.assertEqual(page.locator("[data-tab=finance]").count(),1)

    def test_local_expenses_and_header(self):
        page,_=self.setup_page(width=390)
        page.add_init_script("Object.defineProperty(navigator,'standalone',{get:()=>true})")
        page.goto(self.url+"/expenses/")
        page.locator("#expense-tool [data-expense]").wait_for()
        self.assertEqual(page.locator(".app-profile,.nav-actions a[href='/account/']").count(),0)
        self.assertEqual(page.locator("#site-nav a[href='/account/']").count(),1)
        self.assertEqual(page.locator("footer a[href='/expenses/']").count(),1)
        form=page.locator("[data-expense]")
        form.locator("[name=amount]").fill("125.50")
        form.locator("[name=note]").fill("Groceries QA")
        form.get_by_role("button",name="Add expense").click()
        page.get_by_text("Expense saved on this device.",exact=True).wait_for()
        page.reload()
        page.locator("[data-history]").get_by_text("Groceries QA",exact=False).wait_for()
        page.locator("[data-budget] [name=budget]").fill("500")
        page.get_by_role("button",name="Save budget").click()
        page.locator("[data-summary]").get_by_text("₹374.50",exact=True).wait_for()
        page.locator("[data-history]").get_by_role("button",name="Edit").click()
        form.locator("[name=amount]").fill("100")
        form.get_by_role("button",name="Save changes").click()
        page.locator("[data-summary]").get_by_text("₹400.00",exact=True).wait_for()
        self.assertEqual(page.evaluate("JSON.parse(localStorage.getItem('homehelp-expenses-v1')).rows.length"),1)
        page.once("dialog",lambda d:d.accept())
        page.locator("[data-history]").get_by_role("button",name="Delete").click()
        page.locator("[data-history]").get_by_text("No expenses for this selection.",exact=True).wait_for()
        self.assertTrue(page.evaluate("document.documentElement.scrollWidth<=innerWidth+1"))

    def test_responsive_routes_and_public_footer(self):
        routes=["/","/expenses/","/services/","/services/bathroom/","/book/","/cart/","/cities/","/how-it-works/","/faq/","/account/","/professionals/","/support/","/locality/","/privacy/","/terms/","/cancellation/"]
        routes+=['/'+str(p.parent)+'/' for p in Path('services').glob('*/index.html') if str(p.parent)!='services/bathroom']
        for width in (320,390,768,1024,1440):
            page,_=self.setup_page(width=width)
            for route in routes:
                page.goto(self.url+route)
                page.locator("main .wrap").wait_for()
                self.assertTrue(page.evaluate("document.documentElement.scrollWidth <= innerWidth + 1"),(width,route))
                self.assertEqual(page.locator("html").evaluate("(el)=>getComputedStyle(el).getPropertyValue('--homehelp-ui-contract').trim()"),"3",(width,route))
                self.assertEqual(page.locator('footer a[href="/admin/"],footer a[href="/super-admin/"]').count(),0)
        page,_=self.setup_page(width=320)
        page.goto(self.url+"/")
        page.locator('[data-guide="2"]').click()
        self.assertIn("Send request",page.locator("[data-guide-screen]").inner_text())
        page.locator("[data-install]").first.click()
        page.locator("#install-help").wait_for()
        page.get_by_role("button",name="Close").click()

    def test_installed_responsive_customer_routes(self):
        routes=["/","/expenses/","/services/","/services/hourly-help/","/services/fridge/","/cart/","/book/","/account/","/cities/","/locality/","/support/","/support/?callback=1","/support/?assist=1","/professionals/","/how-it-works/","/faq/","/privacy/","/terms/","/cancellation/"]
        for width,height in ((320,568),(360,640),(390,844),(430,932),(844,390),(768,1024),(1024,768),(1440,900)):
            page,_=self.setup_page(width=width)
            page.set_viewport_size({"width":width,"height":height})
            page.add_init_script("Object.defineProperty(navigator,'standalone',{get:()=>true})")
            for route in routes:
                page.goto(self.url+route)
                page.locator(".app-bottom-nav").wait_for()
                page.locator("main .wrap").wait_for()
                if route=="/book/":
                    page.locator("#booking").wait_for()
                    if height<=520:
                        self.assertEqual(page.locator(".checkout-actions").evaluate("(el)=>getComputedStyle(el).position"),"static")
                if height<=520:
                    self.assertNotEqual(page.locator("#header").evaluate("(el)=>getComputedStyle(el).position"),"sticky")
                self.assertTrue(page.evaluate("document.documentElement.scrollWidth<=innerWidth+1"),(width,height,route))
                nav=page.locator(".app-bottom-nav").bounding_box()
                self.assertGreaterEqual(nav["y"],0,(width,height,route))
                self.assertLessEqual(abs(nav["y"]+nav["height"]-height),2,(width,height,route))
                for link in page.locator(".app-bottom-nav a").all():
                    box=link.bounding_box()
                    self.assertGreaterEqual(box["height"],44,(width,height,route))

    def test_city_launch_manager_permissions_and_readiness(self):
        page,state=self.setup_page("super_admin",390)
        page.goto(self.url+"/super-admin/")
        page.locator("[data-tab=launch]").click()
        page.locator("#launch-city").select_option("QA City")
        page.locator("#launch-select").click()
        self.assertIn("1 selected",page.locator("#launch-count").inner_text())
        page.locator("#launch-price-preview").click()
        page.locator("#launch-status").get_by_text("Current configuration loaded.").wait_for()
        self.assertIn("Published",page.locator("#launch-price-report").inner_text())
        page.locator("#launch-check").click()
        page.locator("#launch-status").get_by_text("0 of 1 PIN codes passed planning checks.").wait_for()
        self.assertIn("Not ready",page.locator("#launch-report").inner_text())
        page.locator("#launch-open").click()
        page.locator("#launch-status").get_by_text("Activation blocked",exact=False).wait_for()
        self.assertFalse(any(x["action"]=="set_zone" for x in state["operations"]))
        self.assertTrue(page.evaluate("document.documentElement.scrollWidth<=innerWidth+1"))
        admin,_=self.setup_page("admin",390)
        admin.goto(self.url+"/admin/")
        admin.locator("[data-tab=overview]").wait_for()
        self.assertEqual(admin.locator("[data-tab=launch]").count(),0)

    def test_super_admin_recurring_and_feedback_controls(self):
        page,state=self.setup_page("super_admin",390)
        state["recurring_plans"]=[{"id":"plan1","service_slug":"hourly-help","zone_id":"z1","recurrence":"weekly","starts_at":"2026-12-05T08:00:00Z","status":"completed","repeat_enabled":True,"total_paise":12000}]
        state["recurring_children"]=[{"id":"child1","starts_at":"2026-12-12T08:00:00Z","status":"requested","total_paise":12000}]
        state["private_reviews"]=[{"id":"r1","booking_id":"b1","rating":2,"comment":"Private QA complaint","created_at":"2026-12-05T08:00:00Z"}]
        state["moderated_reviews"]=[{"id":"r1","rating":2,"comment":"Private QA complaint","published":False},{"id":"r2","rating":5,"comment":"Positive QA review","published":False}]
        page.goto(self.url+"/super-admin/")
        page.locator("[data-tab=recurring]").click()
        page.get_by_role("button",name="View occurrences").click()
        page.locator("#repeat-occurrences").get_by_text("child1").wait_for()
        page.once("dialog",lambda dialog:dialog.accept())
        page.get_by_role("button",name="Stop future visits").click()
        page.locator("#ops-feedback").get_by_text("Recurring plan stopped.").wait_for()
        self.assertTrue(any(x["action"]=="stop_repeat" and x["target"]=="plan1" for x in state["operations"]))
        page.locator("[data-tab=feedback]").click()
        page.get_by_text("Private QA complaint",exact=True).wait_for()
        page.get_by_role("button",name="Open follow-up").click()
        self.assertEqual(page.locator("#feedback-followup input[name=booking_id]").input_value(),"b1")
        page.locator("[data-tab=testimonials]").click()
        page.get_by_text("Not eligible",exact=True).wait_for()
        self.assertEqual(page.locator("[data-cmd=review-publish]").count(),1)
        self.assertTrue(page.evaluate("document.documentElement.scrollWidth<=innerWidth+1"))
        admin,_=self.setup_page("admin",390)
        admin.goto(self.url+"/admin/")
        admin.locator("[data-tab=overview]").wait_for()
        self.assertEqual(admin.locator("[data-tab=feedback], [data-tab=recurring]").count(),0)

    def test_dashboard_section_links_and_catalogue_recovery(self):
        page,_=self.setup_page("super_admin",390)
        page.goto(self.url+"/super-admin/?section=customer-directory")
        page.locator('[data-tab=customer-directory][aria-current=true]').wait_for()
        page.locator('[data-tab=professional-directory]').click()
        self.assertIn("section=professional-directory",page.url)
        page.reload()
        page.locator('[data-tab=professional-directory][aria-current=true]').wait_for()
        page.locator('[data-tab=order-control]').click()
        page.go_back()
        page.locator('[data-tab=professional-directory][aria-current=true]').wait_for()
        page.get_by_role("button",name="Sections",exact=True).click()
        page.locator('.ops-nav-search input').fill("Customer directory")
        self.assertTrue(page.locator('[data-tab=customer-directory]').is_visible())
        self.assertFalse(page.locator('[data-tab=order-control]').is_visible())
        guest,_=self.setup_page(width=390)
        guest.goto(self.url+"/services/?q=nonexistent-service")
        guest.get_by_role("button",name="Show all services").click()
        self.assertEqual(guest.locator("#search").input_value(),"")
        self.assertGreater(guest.locator("#results .service").count(),0)
        guest.goto(self.url+"/services/laundry/")
        guest.locator("#related-services .service").first.wait_for()
        self.assertIn("iron-fold",guest.locator("#related-services .service").first.get_attribute("href"))

    def test_responsive_staff_tabs(self):
        for width in (320,768,1440):
            page,_=self.setup_page("super_admin",width)
            page.goto(self.url+"/super-admin/")
            page.locator("[data-tab=overview]").wait_for()
            tabs=page.locator("[data-tab]").evaluate_all("(els)=>els.map(e=>e.dataset.tab)")
            for tab in tabs:
                page.locator('[data-tab="'+tab+'"]').click()
                page.locator('[data-tab="'+tab+'"][aria-current="true"]').wait_for()
                if tab in ("supply","support","pricing","zones","audit"):
                    panel=page.locator('[data-legacy-tab="'+tab+'"]')
                    panel.wait_for()
                    self.assertTrue(panel.inner_text().strip(),(width,tab))
                else:
                    page.locator("#ops-view").wait_for()
                    page.locator("#ops-view [data-skeleton]").wait_for(state="detached")
                    self.assertNotIn("Unable to load this module",page.locator("#ops-view").inner_text(),(width,tab))
                self.assertTrue(page.evaluate("document.documentElement.scrollWidth <= innerWidth + 1"),(width,tab))
            worker,_=self.setup_page("professional",width)
            worker.goto(self.url+"/worker/")
            worker.locator("#slot-form").wait_for()
            self.assertTrue(worker.evaluate("document.documentElement.scrollWidth <= innerWidth + 1"),width)

    def test_public_pages_do_not_load_staff_javascript(self):
        for route in ("/","/services/","/cities/","/how-it-works/","/book/","/account/"):
            page,_=self.setup_page()
            loaded=[]
            page.on("request",lambda request: loaded.append(request.url))
            page.goto(self.url+route)
            page.locator("main .wrap").wait_for()
            self.assertFalse(any(url.endswith(("/enterprise.js","/workspace.js","/customer-panels.js")) for url in loaded),(route,loaded))
        page,_=self.setup_page("super_admin")
        loaded=[]
        page.on("request",lambda request: loaded.append(request.url))
        page.goto(self.url+"/super-admin/")
        page.locator("[data-tab=overview]").wait_for()
        self.assertTrue(any(url.endswith("/enterprise.js") for url in loaded))

    def test_versioned_visual_contract_and_stale_css(self):
        for width in (320,390,768,1024,1440):
            page,_=self.setup_page(width=width)
            legacy=[]
            def stale(route):
                legacy.append(route.request.url)
                route.fulfill(status=200,content_type="text/css",body="body{font-family:serif}")
            page.route("**/assets/style.css",stale)
            for route in ("/","/how-it-works/"):
                page.goto(self.url+route)
                page.locator(".guide-phone").wait_for()
                self.assertEqual(page.locator("html").evaluate("(el)=>getComputedStyle(el).getPropertyValue('--homehelp-ui-contract').trim()"),"3")
                self.assertEqual(page.locator(".booking-guide").evaluate("(el)=>getComputedStyle(el).display"),"grid")
                self.assertEqual(page.locator(".guide-step").first.evaluate("(el)=>getComputedStyle(el).display"),"flex")
                self.assertEqual(page.locator(".guide-step strong").first.evaluate("(el)=>getComputedStyle(el).display"),"block")
                phone=page.locator(".guide-phone").bounding_box()
                controls=page.locator(".guide-controls").bounding_box()
                self.assertGreaterEqual(phone["width"],190)
                self.assertEqual(page.locator(".guide-phone").evaluate("(el)=>getComputedStyle(el).backgroundColor"),"rgb(255, 255, 255)")
                if width<=600: self.assertLess(phone["y"],controls["y"])
                else: self.assertGreater(phone["x"],controls["x"])
                for n in range(4):
                    page.locator('[data-guide="'+str(n)+'"]').click()
                    self.assertEqual(page.locator('[data-guide="'+str(n)+'"]').get_attribute("aria-pressed"),"true")
                    self.assertTrue(page.locator(".guide-phone").evaluate("(el)=>el.scrollWidth<=el.clientWidth+2"))
                for btn in page.locator("[data-install]").all():
                    self.assertEqual(btn.evaluate("(el)=>getComputedStyle(el).display"),"flex")
                    self.assertGreaterEqual(btn.bounding_box()["height"],44)
                self.assertTrue(page.evaluate("document.documentElement.scrollWidth <= innerWidth + 1"))
            self.assertEqual(legacy,[])

    def test_location_gate_and_unsupported_area(self):
        page,state=self.setup_page(width=390)
        page.goto(self.url)
        page.locator(".quick-book").first.click()
        self.assertEqual(page.locator("#locality-pin").evaluate("(e)=>document.activeElement===e"),True)
        self.open_location(page)
        page.locator("#estimate-city").select_option("Kanpur")
        self.open_location(page)
        page.locator("#locality-pin").fill("208027")
        self.open_location(page)
        page.locator("#locality-check button").click()
        page.locator("#locality-title").get_by_text("Online booking not open here yet").wait_for()
        self.assertIn("pin=208027",page.locator("#locality-demand").get_attribute("href"))
        page.locator(".quick-book").first.click()
        page.locator(".inquiry-summary").get_by_text("208027",exact=False).wait_for()
        self.assertIn("assist=1",page.url)
        page.goto(self.url+"/services/hourly-help/")
        page.locator("#detail-assist").wait_for()
        self.assertFalse(page.locator("#add").is_visible())
        self.assertEqual(len(state["bookings"]),0)
        self.open_location(page)
        page.locator("#locality-pin").fill("999998")
        self.open_location(page)
        page.locator("#locality-check button").click()
        page.locator("#add").get_by_text("Add to cart").wait_for()
        page.locator("#add").click()
        page.get_by_text("Continue to checkout").wait_for()

    def test_live_price_requires_confirmed_pin(self):
        page,state=self.setup_page()
        page.goto(self.url)
        price=page.locator("[data-service-price=hourly-help]")
        self.assertFalse(price.is_visible())
        for city,pin,amount in (("Mumbai","400001","₹119.00"),("Kanpur","208001","₹89.00")):
            self.open_location(page)
            page.locator("#estimate-city").select_option(city)
            self.assertEqual(page.locator("#locality-pin").input_value(),"")
            self.assertEqual(page.locator("#locality-pin").get_attribute("placeholder"),"e.g. "+pin)
            price.get_by_text("Est. from "+amount,exact=False).wait_for()
        self.assertEqual(state["price_requests"],[])
        self.open_location(page)
        page.locator("#locality-pin").fill("999998")
        self.open_location(page)
        page.locator("#locality-check button").click()
        price.get_by_text("₹120.00",exact=False).wait_for()
        self.assertNotIn("Est.",price.inner_text())
        self.open_location(page)
        page.locator("#locality-pin").fill("208027")
        self.assertFalse(price.is_visible())
        self.open_location(page)
        page.locator("#locality-check button").click()
        page.locator("#locality-feedback").get_by_text("Online booking is not available",exact=False).wait_for()
        price.get_by_text("Est. from ₹89.00",exact=False).wait_for()
        page.goto(self.url+"/services/hourly-help/")
        page.locator("#detail-assist").wait_for()
        page.locator("#detail-price").get_by_text("Est. ₹159.00",exact=False).wait_for()
        self.assertFalse(page.locator("#add").is_visible())
        page.goto(self.url+"/cities/")
        self.assertNotIn("mapped PIN",page.locator("main").inner_text())
        self.assertNotIn("₹",page.locator("main").inner_text())
        page.locator('a[href="/locality/?city=Lucknow"]').click()
        self.assertEqual(page.locator("#locality-form [name=pincode]").input_value(),"")

    def test_all_service_unavailable_lifecycle(self):
        page,state=self.setup_page("customer",320)
        state["no_zones"]=True
        page.goto(self.url+"/")
        links=page.locator(".services-grid .service").evaluate_all("(els)=>els.map(e=>e.href)")
        self.assertEqual(len(links),20)
        for link in links:
            page.goto(link)
            self.open_location(page)
            page.locator("#locality-pin").fill("208027")
            self.open_location(page)
            page.locator("#locality-check button").click()
            page.locator("#detail-assist").wait_for()
            self.assertFalse(page.locator("#add").is_visible())
            self.assertIn("Est.",page.locator("#detail-price").inner_text())
            self.assertFalse(page.locator("#locality-assist").is_visible())
            href=page.locator("#detail-assist").get_attribute("href")
            self.assertIn("service="+link.rstrip("/").split("/")[-1],href)
            self.assertIn("pin=208027",href)
            self.assertTrue(page.evaluate("document.documentElement.scrollWidth<=innerWidth+1"),link)
            page.locator(".detail-media img").evaluate("(el)=>el.decode()")
            self.assertTrue(page.locator(".detail-media img").evaluate("(el)=>el.clientWidth<=el.naturalWidth && el.clientWidth>0"),link)
        page.goto(self.url+"/services/fridge/")
        page.locator("#detail-assist").click()
        form=page.locator("#assisted-form")
        form.wait_for()
        self.assertEqual(form.locator("[name=service_slug]").input_value(),"fridge")
        self.assertEqual(form.locator("[name=pincode]").input_value(),"208027")
        form.locator("[name=phone]").fill("9999999999")
        form.locator("[name=consent]").check()
        form.get_by_role("button",name="Send service inquiry").click()
        page.get_by_role("heading",name="Request received").wait_for()
        self.assertEqual(len(state["support"]),1)
        self.assertEqual(len(state["bookings"]),0)
        self.assertIn("Fridge",state["support"][0]["message"])

    def test_missing_price_and_retry_customer_journey(self):
        page,state=self.setup_page(width=320)
        state["no_prices"]=True
        page.goto(self.url+"/services/fridge/")
        self.open_location(page)
        page.locator("#locality-pin").fill("999998")
        self.open_location(page)
        page.locator("#locality-check button").click()
        page.locator(".locality-result[data-state=price]").wait_for()
        self.assertTrue(page.locator("#locality-reassurance").is_visible())
        self.assertFalse(page.locator("#detail-price").is_visible())
        self.assertFalse(page.locator("#add").is_visible())
        self.assertIn("Request price",page.locator("#detail-assist").inner_text())
        page.locator("#detail-assist").click()
        page.locator(".inquiry-summary").get_by_text("Fridge cleaning").wait_for()
        page.locator(".inquiry-summary").get_by_text("999998",exact=False).wait_for()
        page.locator("#login").wait_for()
        self.assertEqual(len(state["bookings"]),0)
        self.assertEqual(len(state["support"]),0)
        self.assertTrue(page.evaluate("document.documentElement.scrollWidth<=innerWidth+1"))
        state["no_prices"]=False
        state["price_error"]=True
        page.goto(self.url+"/services/bathroom/")
        page.locator(".locality-result[data-state=error]").wait_for()
        self.assertEqual(page.locator("#locality-check button").inner_text(),"Try again")
        self.assertTrue(page.locator("#detail-assist").is_visible())
        state["price_error"]=False
        self.open_location(page)
        page.locator("#locality-check button").click()
        page.locator("#detail-price").get_by_text("₹150.00",exact=False).wait_for()
        self.assertFalse(page.locator("#locality-reassurance").is_visible())
        self.assertTrue(page.locator("#add").is_visible())

    def test_service_specific_availability_and_no_overlap(self):
        for width in (320,390,768,1440):
            page,state=self.setup_page(width=width)
            page.goto(self.url+"/services/fridge/")
            self.open_location(page)
            page.locator("#locality-pin").fill("999998")
            self.open_location(page)
            page.locator("#locality-check button").click()
            page.locator("#detail-assist").wait_for()
            self.assertFalse(page.locator("#add").is_visible())
            self.assertIn("Online booking for this service is not open",page.locator("#locality-feedback").inner_text())
            feedback=page.locator("#locality-feedback").bounding_box()
            action=page.locator("#detail-assist").bounding_box()
            self.assertGreaterEqual(action["y"],feedback["y"]+feedback["height"])
            self.assertTrue(page.evaluate("document.documentElement.scrollWidth<=innerWidth+1"))
            page.goto(self.url+"/services/bathroom/")
            page.locator("#detail-price").get_by_text("₹150.00",exact=False).wait_for()
            self.assertTrue(page.locator("#add").is_visible())
            self.assertFalse(page.locator("#detail-assist").is_visible())

    def test_unlisted_city_request_lifecycle(self):
        page,state=self.setup_page(width=320)
        page.goto(self.url+"/services/fridge/")
        self.open_location(page)
        city=page.locator("#estimate-city")
        self.assertGreaterEqual(city.bounding_box()["height"],44)
        self.assertLessEqual(city.bounding_box()["height"],52)
        self.assertEqual(city.evaluate("(e)=>getComputedStyle(e).fontSize"),"16px")
        city.select_option("__other_city__")
        page.locator("#locality-other-city input").fill("Pune")
        self.open_location(page)
        page.locator("#locality-pin").fill("411001")
        self.open_location(page)
        page.locator("#locality-check button").click()
        page.locator("#detail-assist").wait_for()
        self.assertIn("city=Pune",page.locator("#detail-assist").get_attribute("href"))
        self.assertIn("pin=411001",page.locator("#detail-assist").get_attribute("href"))
        self.assertFalse(page.locator("#add").is_visible())
        page.goto(self.url+"/locality/")
        form=page.locator("#locality-form")
        self.assertEqual(form.locator("[name=city]").input_value(),"Pune")
        self.assertEqual(form.locator("[name=pincode]").input_value(),"411001")
        form.get_by_role("button",name="Request my area").click()
        page.locator("#locality-auth #login").wait_for()
        self.assertEqual(len(state.get("localities",[])),0)
        page.locator("#login input[name=email]").fill("qa@example.test")
        page.locator("#login input[name=password]").fill("fixture-password")
        page.locator("#auth-submit").click()
        page.locator("#locality-auth").wait_for(state="hidden")
        self.assertEqual(form.locator("[name=city]").input_value(),"Pune")
        form.get_by_role("button",name="Request my area").click()
        form.locator("#status").get_by_text("Your interest is registered.",exact=False).wait_for()
        page.locator("#locality-history").get_by_text("Pune · 411001").wait_for()
        form.get_by_role("button",name="Request my area").click()
        form.locator("#status").get_by_text("Your interest is registered.",exact=False).wait_for()
        self.assertEqual(len(state["localities"]),1)
        self.assertEqual(len(state["bookings"]),0)
        self.assertTrue(page.evaluate("document.documentElement.scrollWidth<=innerWidth+1"))

    def test_checkout_scoped_pin_outside_initial_zone_list(self):
        page,state=self.setup_page(width=390)
        state["only_scoped_zone"]=True
        page.goto(self.url+"/book/")
        page.locator("#checkout-pin").fill("999998")
        page.locator("#check-booking-pin").click()
        page.locator("#price").get_by_text("₹120.00",exact=False).wait_for()
        self.assertEqual(page.locator("#checkout-city").input_value(),"QA City")
        self.assertEqual(page.locator("#booking-zone").input_value(),"z1")
        page.locator("#checkout-pin").fill("411001")
        self.assertEqual(page.locator("#checkout-city").input_value(),"")
        page.locator("#check-booking-pin").click()
        page.locator("#checkout-reason").get_by_text("not taking online bookings",exact=False).wait_for()
        self.assertNotIn("QA+City",page.locator("#assist-booking").get_attribute("href"))

    def test_city_switch_clears_old_pin_and_estimate(self):
        page,state=self.setup_page(width=320)
        page.goto(self.url+"/services/fridge/")
        self.open_location(page)
        page.locator("#estimate-city").select_option("Kanpur")
        self.open_location(page)
        page.locator("#locality-pin").fill("208027")
        self.open_location(page)
        page.locator("#locality-check button").click()
        page.locator("#detail-assist").wait_for()
        self.open_location(page)
        page.locator("#estimate-city").select_option("Pune")
        self.assertEqual(page.locator("#locality-pin").input_value(),"")
        self.assertEqual(page.locator("#locality-pin").get_attribute("placeholder"),"e.g. 411001")
        page.locator("#detail-price").get_by_text("Est. ₹219.00",exact=False).wait_for()
        self.open_location(page)
        page.locator("#estimate-city").select_option("__other_city__")
        page.locator("#locality-other-city input").fill("Jabalpur")
        self.assertEqual(page.locator("#locality-pin").input_value(),"")
        self.assertEqual(page.locator("#locality-pin").get_attribute("placeholder"),"6-digit PIN code")
        self.assertIn("Not a confirmed price",page.locator("#detail-price").inner_text())
        self.assertTrue(page.evaluate("document.documentElement.scrollWidth<=innerWidth+1"))

    def test_unlisted_checkout_city_and_confirmed_zone(self):
        page,state=self.setup_page(width=390)
        page.goto(self.url+"/book/")
        page.locator("#checkout-city").select_option("__other_city__")
        page.locator("#checkout-other-city input").fill("Pune")
        page.locator("#checkout-pin").fill("411001")
        page.locator("#check-booking-pin").click()
        self.assertFalse(page.locator("#submit").is_enabled())
        self.assertIn("city=Pune",page.locator("#assist-booking").get_attribute("href"))
        page.locator("#checkout-pin").fill("999998")
        page.locator("#check-booking-pin").click()
        page.locator("#price").get_by_text("₹120.00",exact=False).wait_for()
        self.assertEqual(page.locator("#checkout-city").input_value(),"QA City")
        self.assertFalse(page.locator("#checkout-other-city").is_visible())

    def test_callback_busy_phone_guest_and_tracking(self):
        page,state=self.setup_page(width=320)
        page.goto(self.url+"/support/?callback=1&topic=booking")
        form=page.locator("#callback-form")
        self.assertEqual(form.locator("[name=topic]").input_value(),"booking")
        form.locator("[name=phone]").fill("9999999999")
        form.locator("[name=window]").select_option("Afternoon (12–4 PM)")
        form.locator("[name=details]").fill("Test callback about rescheduling")
        form.locator("[name=consent]").check()
        form.get_by_role("button",name="Request callback").click()
        page.locator("#callback-auth #login").wait_for()
        self.assertIn("9999999999",page.locator("#callback-email a").get_attribute("href"))
        self.assertEqual(len(state["support"]),0)
        page.locator("#login input[name=email]").fill("qa@example.test")
        page.locator("#login input[name=password]").fill("fixture-password")
        page.locator("#auth-submit").click()
        page.locator("#callback-auth").wait_for(state="hidden")
        self.assertEqual(form.locator("[name=phone]").input_value(),"9999999999")
        self.assertEqual(form.locator("[name=details]").input_value(),"Test callback about rescheduling")
        form.get_by_role("button",name="Request callback").click()
        form.get_by_role("heading",name="Callback requested").wait_for()
        self.assertEqual(len(state["support"]),1)
        self.assertIn("Callback requested",state["support"][0]["subject"])
        self.assertIn("Afternoon",state["support"][0]["message"])
        self.assertEqual(len(state["bookings"]),0)
        form.get_by_role("link",name="Track support requests").click()
        page.locator("#support-history").get_by_text("Callback requested · awaiting team review",exact=False).wait_for()
        self.assertTrue(page.evaluate("document.documentElement.scrollWidth<=innerWidth+1"))

    def test_callback_access_from_checkout_and_footer(self):
        page,state=self.setup_page(width=390)
        page.goto(self.url+"/book/")
        page.locator(".checkout-help-link").wait_for()
        page.locator(".checkout-help-link").click()
        page.locator("#callback-form").wait_for()
        self.assertEqual(page.locator("#callback-form [name=topic]").input_value(),"booking")
        self.assertEqual(page.locator('.footer-contact a[href="/support/?callback=1"]').count(),1)

    def test_compact_location_all_cities_guest_inquiry(self):
        page,state=self.setup_page(width=390)
        state["no_zones"]=True
        page.goto(self.url+"/services/hourly-help/")
        page.locator("#location-edit").wait_for()
        self.assertFalse(page.locator("#locality-pin").is_visible())
        cities=json.loads(Path("src/launch-pricing.js").read_text().split("export const launchCities=",1)[1].split(";",1)[0])
        self.assertEqual(len(cities),32)
        cities.sort(key=lambda item:item[0]=="Pune")
        for city,tier,pins in cities:
            pin="208027" if city=="Kanpur" else pins[0]
            self.open_location(page)
            page.locator("#estimate-city").select_option(city)
            page.locator("#locality-pin").fill(pin)
            page.locator("#locality-check button").click()
            page.locator("#locality-title").get_by_text("Online booking not open here yet").wait_for()
            self.assertFalse(page.locator("#locality-pin").is_visible())
            self.assertFalse(page.locator("#locality-demand").is_visible())
            self.assertFalse(page.locator(".detail-actions a[href='/cart/']").is_visible())
            self.assertIn(pin,page.locator("#app-location-label").inner_text())
            expected=["₹159.00","₹179.00","₹219.00"][tier]
            self.assertIn("Est. "+expected,page.locator('[data-minutes="60"]').inner_text())
            self.assertIn("Not a confirmed price",page.locator("#detail-price").inner_text())
            self.assertIn("sign in or create an account",page.locator("#visit-next-step").inner_text())
        page.locator("#detail-assist").click()
        page.locator("#login").wait_for()
        page.locator("#login input[name=email]").fill("qa@example.test")
        page.locator("#login input[name=password]").fill("fixture-password")
        page.locator("#auth-submit").click()
        form=page.locator("#assisted-form")
        form.wait_for()
        self.assertEqual(form.locator("[name=pincode]").input_value(),"411001")
        self.assertEqual(form.locator("[name=city]").input_value(),"Pune")
        form.locator("[name=phone]").fill("9999999999")
        form.locator("[name=consent]").check()
        form.get_by_role("button",name="Send service inquiry").click()
        page.get_by_role("heading",name="Request received").wait_for()
        page.get_by_text("Request reference: ticket1").wait_for()
        self.assertEqual(len(state["support"]),1)
        self.assertEqual(len(state["bookings"]),0)

    def test_assisted_request_and_contact(self):
        page,state=self.setup_page("customer",320)
        page.goto(self.url+"/book/?mode=scheduled&service=bathroom")
        page.locator("#assist-booking").wait_for()
        page.locator("#assist-booking").click()
        form=page.locator("#assisted-form")
        form.wait_for()
        self.assertEqual(form.locator("[name=service_slug]").input_value(),"bathroom")
        self.assertEqual(form.locator("[name=mode]").input_value(),"scheduled")
        form.locator("[name=city]").fill("Kanpur")
        form.locator("[name=pincode]").fill("208021")
        form.locator("[name=phone]").fill("9999999999")
        form.locator("[name=consent]").check()
        form.get_by_role("button",name="Send service inquiry").click()
        page.get_by_role("heading",name="Request received").wait_for()
        self.assertEqual(len(state["support"]),1)
        self.assertEqual(len(state["bookings"]),0)
        self.assertIn("208021",state["support"][0]["subject"])
        page.get_by_role("link",name="View support requests").click()
        page.locator("#support-history").get_by_text("Assisted visit",exact=False).wait_for()
        self.assertTrue(page.locator('a[href="tel:+919889305803"]').count()>0)
        self.assertTrue(page.locator('a[href="mailto:neurolinkx1@gmail.com"]').count()>0)
        self.assertTrue(page.evaluate("document.documentElement.scrollWidth <= innerWidth + 1"))
        guest,_=self.setup_page()
        guest.goto(self.url+"/support/?assist=1")
        guest.locator("#login").wait_for()
        self.assertTrue(guest.locator('a[href="tel:+919889305803"]').count()>0)
        self.assertEqual(guest.locator("#assisted-form").count(),0)

    def test_brand_launcher_and_startup_skeleton(self):
        page,_=self.setup_page(width=320)
        manifest=json.loads(page.request.get(self.url+"/manifest.webmanifest").text())
        self.assertEqual(manifest["name"],"HomeHelp")
        self.assertEqual(manifest["short_name"],"HomeHelp")
        self.assertEqual(manifest["id"],"/")
        for icon in manifest["icons"]:
            expected=int(icon["sizes"].split("x")[0])
            page.goto(self.url+icon["src"])
            self.assertEqual(page.locator("img").evaluate("(img)=>[img.naturalWidth,img.naturalHeight]"),[expected,expected])
        page.goto(self.url+"/account/")
        self.assertEqual(page.locator('link[rel="apple-touch-icon"]').get_attribute("href"),"/assets/homehelp-icon-v2-192.png")
        page.locator("#login").wait_for()
        self.assertEqual(page.locator("[data-skeleton]").count(),0)
        self.assertEqual(page.locator(".startup-retry").count(),0)
        self.assertTrue(page.evaluate("document.documentElement.scrollWidth<=innerWidth+1"))
        ctx=self.browser.new_context(java_script_enabled=False,viewport={"width":320,"height":844})
        self.addCleanup(ctx.close)
        static=ctx.new_page()
        for route,kind in (("/book/","form"),("/account/","list"),("/admin/","dashboard")):
            static.goto(self.url+route)
            self.assertEqual(static.locator("main [data-skeleton]").count(),1)
            self.assertEqual(static.locator("main [data-skeleton]").get_attribute("data-skeleton"),kind)
            self.assertTrue(static.locator(".startup-retry a").first.is_visible())
        static.goto(self.url+"/")
        self.assertEqual(static.locator("[data-skeleton]").count(),0)
        self.assertTrue(static.locator("main h1").is_visible())

    def test_checkout_loading_failure_recovery(self):
        page,_=self.setup_page(width=320)
        page.route("**/rest/v1/services?**",lambda r:r.abort())
        page.goto(self.url+"/book/")
        panel=page.locator("#booking-area")
        panel.get_by_text("Could not check availability right now.",exact=False).wait_for()
        self.assertEqual(panel.locator("[data-skeleton]").count(),0)
        self.assertTrue(panel.get_by_role("button",name="Try again").is_visible())
        page.unroute("**/rest/v1/services?**")
        panel.get_by_role("button",name="Try again").click()
        page.locator("#booking").wait_for()
        self.assertEqual(page.locator("[data-skeleton]").count(),0)

    def test_static_public_seo_without_javascript(self):
        ctx=self.browser.new_context(java_script_enabled=False,viewport={"width":320,"height":844})
        self.addCleanup(ctx.close)
        page=ctx.new_page()
        for route in ("/","/services/","/services/bathroom/","/cities/","/support/","/how-it-works/"):
            page.goto(self.url+route)
            self.assertTrue(page.locator("main h1").inner_text().strip())
            self.assertIn("index, follow",page.locator('meta[name="robots"]').get_attribute("content"))
            self.assertEqual(page.locator('link[rel="canonical"]').get_attribute("href"),"https://homehelp-os.vercel.app"+route)
            self.assertEqual(page.locator("main .loading").count(),0)
            self.assertTrue(page.evaluate("document.documentElement.scrollWidth <= innerWidth + 1"))
        for route in ("/account/","/worker/","/admin/","/super-admin/","/book/","/cart/"):
            page.goto(self.url+route)
            self.assertIn("noindex",page.locator('meta[name="robots"]').get_attribute("content"))

    def test_first_login_setup_saves_contact_default_address_and_reuses_checkout(self):
        page,state=self.setup_page("customer",390)
        state["addresses"]=[]
        state["preferences"]=[]
        state["contact"]={}
        page.goto(self.url+"/account/")
        page.get_by_role("button",name="Add contact & address").click()
        form=page.locator("#setup-form")
        form.locator("[name=full_name]").fill("QA New Customer")
        form.locator("[name=phone]").fill("9876543210")
        form.locator("[name=pin]").fill("999998")
        form.locator("[name=city]").fill("QA City")
        form.locator("[name=address]").fill("Fictional first saved QA address")
        form.get_by_role("button",name="Save & continue").click()
        page.wait_for_url(self.url+"/")
        self.assertEqual(state["contact"]["phone"],"9876543210")
        self.assertEqual(state["preferences"][0]["default_address_id"],state["addresses"][0]["id"])
        self.assertEqual(len(state["addresses"]),1)
        page.goto(self.url+"/book/")
        page.locator("#price").get_by_text("₹120.00",exact=False).wait_for()
        page.wait_for_function("document.querySelector('#booking textarea[name=address]')?.value==='Fictional first saved QA address'")
        page.locator("#checkout-contact-summary").wait_for()
        self.assertIn("9876543210",page.locator("#checkout-contact-summary").inner_text())
        self.assertEqual(len(state["bookings"]),0)

    def test_checkout_can_save_address_without_booking_coverage(self):
        page,state=self.setup_page("customer",390)
        state["addresses"]=[]
        state["preferences"]=[]
        state["no_zones"]=True
        page.goto(self.url+"/book/")
        page.locator("#checkout-pin").fill("208027")
        page.locator("#check-booking-pin").click()
        page.get_by_text("not taking online bookings",exact=False).wait_for()
        page.locator("#booking textarea[name=address]").fill("Fictional QA checkout address")
        page.locator("#save-visit-address").click()
        page.get_by_text("Address saved for future visits.",exact=False).wait_for()
        self.assertEqual(state["addresses"][0]["pincode"],"208027")
        self.assertEqual(len(state["bookings"]),0)
        self.assertTrue(page.locator("#submit").is_disabled())

    def test_address_book_without_active_service_zones(self):
        page,state=self.setup_page("customer",320)
        state["addresses"]=[]
        state["preferences"]=[]
        state["no_zones"]=True
        page.goto(self.url+"/account/?view=addresses")
        page.locator("#add-saved-address").click()
        form=page.locator("#address-form")
        self.assertTrue(form.get_by_role("button",name="Save address").is_enabled())
        form.locator("[name=pin]").fill("208027")
        form.locator("[name=city]").fill("Kanpur")
        form.locator("[name=address]").fill("Fictional QA street address")
        form.get_by_role("button",name="Save address").click()
        page.get_by_text("Address saved. Online booking is not open at this PIN yet.").wait_for()
        self.assertEqual(len(state["addresses"]),1)
        self.assertIsNone(state["addresses"][0]["zone_id"])
        self.assertEqual(state["addresses"][0]["pincode"],"208027")
        page.get_by_role("button",name="Use this address").click()
        page.wait_for_url(self.url+"/")
        self.assertEqual(page.evaluate("sessionStorage.getItem('homehelp-estimate-pin')"),"208027")
        self.assertIsNone(page.evaluate("sessionStorage.getItem('homehelp-zone')"))
        self.assertEqual(len(state["bookings"]),0)
        self.assertTrue(page.evaluate("document.documentElement.scrollWidth<=innerWidth+1"))

    def test_customer_account_views_and_optional_forms(self):
        page,state=self.setup_page("customer",320)
        page.goto(self.url+"/account/")
        page.get_by_text("No bookings yet",exact=True).wait_for()
        self.assertEqual(page.locator("#address-form").count(),0)
        self.assertEqual(page.locator("#preferences-form").count(),0)
        self.assertEqual(page.locator("[data-contact]").count(),0)
        nav=page.get_by_role("navigation",name="Your account")
        nav.get_by_role("link",name="Addresses").click()
        page.get_by_role("button",name="Add an address").wait_for()
        self.assertFalse(page.locator("#address-form").is_visible())
        page.get_by_role("button",name="Add an address").click()
        self.assertTrue(page.locator("#address-form").is_visible())
        page.locator("#cancel-address").click()
        self.assertFalse(page.locator("#address-form").is_visible())
        nav.get_by_role("link",name="Preferences").click()
        page.locator("#preferences-form").wait_for()
        self.assertEqual(page.locator("#address-form").count(),0)
        self.assertIn("60 minutes",page.locator("#preferences-form select[name=minutes]").inner_text())
        nav.get_by_role("link",name="Contact details").click()
        page.locator("[data-contact]").wait_for()
        self.assertEqual(page.locator("[data-contact] input[name=phone]").input_value(),"9876543210")
        nav.get_by_role("link",name="Bookings").click()
        page.get_by_text("No bookings yet",exact=True).wait_for()
        self.assertTrue(page.evaluate("document.documentElement.scrollWidth<=innerWidth+1"))

    def test_missing_contact_is_required_only_at_checkout(self):
        page,state=self.setup_page("customer",390)
        state["contact"]={}
        page.goto(self.url+"/account/")
        page.get_by_text("No bookings yet",exact=True).wait_for()
        self.assertEqual(page.locator("input[name=contact_phone]").count(),0)
        page.goto(self.url+"/book/")
        page.locator("#checkout-contact").wait_for()
        page.locator("#checkout-pin").fill("999998")
        page.locator("#check-booking-pin").click()
        page.locator("#price").get_by_text("₹120.00",exact=False).wait_for()
        page.locator("#booking textarea[name=address]").fill("Fictional checkout address for QA")
        page.get_by_text("Enter your name and 10-digit mobile number",exact=False).wait_for()
        self.assertFalse(page.locator("#submit").is_enabled())
        page.locator("[name=contact_name]").fill("QA New Customer")
        page.locator("[name=contact_phone]").fill("9876543210")
        self.assertTrue(page.locator("#submit").is_enabled())
        page.on("dialog",lambda d:d.accept())
        page.locator("#submit").click()
        page.wait_for_url("**/account/?received=b1")
        self.assertEqual(state["contact"]["phone"],"9876543210")
        self.assertEqual(state["contact"]["address"],"Fictional checkout address for QA")
        self.assertEqual(len(state["bookings"]),1)

    def test_customer_live_visit_confirmation(self):
        page,state=self.setup_page("customer",390)
        state["bookings"].append({"id":"b-live","service_slug":"hourly-help","status":"requested","starts_at":"2027-01-01T10:00:00Z","total_paise":12000,"mode":"scheduled"})
        page.goto(self.url+"/account/")
        panel=page.locator("#live-booking-status")
        panel.get_by_text("confirmation pending",exact=False).wait_for()
        state["bookings"][0]["status"]="assigned"
        panel.get_by_role("button",name="Refresh").click()
        panel.get_by_text("Professional accepted",exact=False).wait_for()
        self.assertEqual(page.locator("#bookings .record").count(),1)
        self.assertEqual(page.locator("[data-booking-status]").inner_text(),"Professional confirmed")
        self.assertIn("999998",panel.inner_text())
        state["bookings"][0]["status"]="completed"
        panel.get_by_role("button",name="Refresh").click()
        page.locator("[data-booking-status]").get_by_text("Completed",exact=True).wait_for()
        self.assertTrue(page.locator("#bookings [data-action=review]").is_visible())
        self.assertFalse(page.locator("#bookings [data-action=cancel]").is_visible())

    def test_optional_upi_and_admin_payment_review(self):
        page,state=self.setup_page("customer",390)
        state["bookings"].append({"id":"b1","service_slug":"hourly-help","status":"completed","starts_at":"2027-01-01T10:00:00Z","total_paise":12000,"mode":"scheduled"})
        page.goto(self.url+"/account/")
        page.get_by_role("button",name="Payment options").click()
        panel=page.locator("[data-payment-panel]")
        panel.locator("svg.payment-qr").wait_for()
        panel.locator("[name=reference]").fill("QATEST000123")
        panel.get_by_role("button",name="Submit payment reference").click()
        panel.get_by_text("Awaiting bank verification",exact=True).wait_for()
        self.assertEqual(state["collection_state"],"submitted")
        self.assertEqual(panel.locator("svg.payment-qr").count(),0)
        staff,staff_state=self.setup_page("admin",390)
        staff.goto(self.url+"/admin/?section=customer-payments")
        staff.get_by_role("button",name="Verify UPI receipt").click()
        staff.locator("[data-detail] [name=reason]").fill("Fictional QA bank review")
        staff.locator("[data-detail] [name=confirmed]").check()
        staff.get_by_role("button",name="Save payment decision").click()
        staff.get_by_text("Payment record updated.",exact=True).wait_for()
        self.assertEqual(staff_state["collection_state"],"verified")
        staff.goto(self.url+"/admin/?section=workers")
        staff.locator("[data-applications] [data-app]").wait_for()
        staff.get_by_role("link",name="Review identity documents").click()
        staff.locator('[data-tab=partner-security][aria-current=true]').wait_for()

    def test_partner_location_and_accept_release(self):
        page,state=self.setup_page("professional",390)
        page.goto(self.url+"/worker/")
        form=page.locator("[data-location-form] form")
        form.locator("[name=zone_id]").select_option("z1")
        form.locator("[name=km]").fill("3")
        form.get_by_role("button",name="Save work location").click()
        form.get_by_text("Work location saved.",exact=True).wait_for()
        self.assertEqual(state["work_location"]["max_metres"],3000)
        page.locator("#worker-offers").get_by_role("button",name="Accept visit").click()
        page.locator("#partner-visit-list").get_by_text("Fictional QA address",exact=True).wait_for()
        page.once("dialog",lambda d:d.accept())
        page.get_by_role("button",name="Release visit").click()
        page.locator("#partner-visit-list").get_by_text("No assigned visits.",exact=True).wait_for()
        self.assertTrue(state["released"])

    def test_operations_order_controls_and_customer_directory(self):
        page,state=self.setup_page("super_admin",390)
        page.goto(self.url+"/super-admin/")
        page.locator("[data-tab=order-control]").click()
        page.get_by_text("qa@example.com",exact=False).wait_for()
        page.locator("[data-order-id] input").fill("Check staffing")
        page.get_by_role("button",name="Keep waiting").click()
        page.get_by_text("Operations: waiting",exact=False).wait_for()
        self.assertEqual(state["review_state"],"waiting")
        page.get_by_role("button",name="Accept order").click()
        page.get_by_text("Operations: accepted",exact=False).wait_for()
        page.get_by_role("button",name="Assign & confirm worker").click()
        form=page.locator("[data-staff-action=staff_assign]")
        form.locator("[name=reason]").fill("Worker confirmed by phone")
        form.locator("[name=consent]").check()
        form.get_by_role("button",name="Confirm assignment").click()
        page.get_by_text("Visit updated successfully.",exact=True).wait_for()
        self.assertTrue(state["staff_assigned"]["consent_confirmed"])
        page.locator("[data-tab=professional-directory]").click()
        page.locator("#ops-view").get_by_text("worker@example.com",exact=False).wait_for()
        page.locator("[data-tab=customer-directory]").click()
        page.get_by_role("button",name="Details & history").click()
        page.get_by_text("Home: Fictional QA address",exact=True).wait_for()
        page.locator("[data-tab=hubs]").click()
        form=page.locator("[data-plus-detail] form")
        form.locator("[name=name]").fill("QA Hub")
        form.locator("[name=zone_id]").select_option("z1")
        form.locator("[name=capacity]").fill("20")
        form.locator("[name=active]").check()
        form.get_by_role("button",name="Save hub").click()
        page.get_by_text("QA Hub",exact=True).wait_for()
        page.locator("[data-tab=performance]").click()
        page.locator("#ops-view").get_by_text("QA Professional",exact=True).wait_for()
        page.locator("[name=booking_id]").fill("b1")
        page.locator("[name=amount]").fill("50")
        page.locator("[name=reason]").fill("QA incentive")
        page.get_by_role("button",name="Record incentive").click()
        page.get_by_text("Incentive recorded; payout not processed.",exact=True).wait_for()
        self.assertEqual(state["incentive"]["amount_paise"],5000)

    def test_partner_private_controls_and_settlement(self):
        worker,state=self.setup_page("professional",390)
        worker.goto(self.url+"/worker/")
        worker.locator("#partner-verification").get_by_text("Verification & payments",exact=True).wait_for()
        worker.locator("#partner-verification").get_by_role("button",name="Mark read").click()
        worker.locator("#partner-verification").get_by_text("No notifications.",exact=True).wait_for()
        self.assertTrue(state["notice_read"])
        staff,admin_state=self.setup_page("super_admin",390)
        staff.goto(self.url+"/super-admin/?section=partner-security")
        staff.locator("#ops-view").get_by_role("button",name="Suspend",exact=True).click()
        staff.locator("[data-detail] [name=reason]").fill("QA test hold")
        staff.locator("[data-detail]").get_by_role("button",name="Confirm",exact=True).click()
        staff.locator("#ops-view").get_by_role("button",name="Return to onboarding").wait_for()
        self.assertTrue(admin_state["suspended"])
        staff.locator("[data-tab=settlements]").click()
        staff.get_by_role("button",name="Record external payment").click()
        staff.locator("[data-detail] [name=reference]").fill("QA-12345")
        staff.locator("[data-detail] [name=confirmed]").check()
        staff.get_by_role("button",name="Record settlement").click()
        staff.locator("#ops-view").get_by_text("Recorded: QA-12345",exact=False).wait_for()
        self.assertTrue(admin_state["settled"])

    def test_super_admin_live_allocation(self):
        page,_=self.setup_page("super_admin",390)
        page.goto(self.url+"/super-admin/")
        page.locator("[data-tab=allocation-live]").click()
        page.get_by_text("Live allocation monitor",exact=True).wait_for()
        page.get_by_text("Declined today",exact=True).wait_for()
        self.assertIn("999998",page.locator("[data-sync-body]").inner_text())
        self.assertTrue(page.evaluate("document.documentElement.scrollWidth<=innerWidth+1"))

    def test_partner_self_registration_and_progress(self):
        page,state=self.setup_page("customer",390)
        page.goto(self.url+"/professionals/")
        form=page.locator("#partner-apply")
        form.locator("[name=full_name]").fill("QA Worker")
        form.locator("[name=phone]").fill("9876543210")
        form.locator("[name=city]").fill("QA City")
        form.locator("[name=skills]").fill("Cleaning")
        form.get_by_role("button",name="Submit application").click()
        page.get_by_text("Application received",exact=True).wait_for()
        page.get_by_role("link",name="Continue to onboarding").click()
        page.get_by_text("Application progress",exact=True).wait_for()
        self.assertEqual(page.locator(".partner-progress li").count(),5)
        self.assertEqual(page.locator("#worker-offers").count(),0)
        upload=page.locator("[data-kyc-upload]")
        upload.locator("input[type=file]").set_input_files({"name":"qa.png","mimeType":"image/png","buffer":b"fictional test image bytes"})
        upload.get_by_role("button",name="Upload privately").click()
        page.locator("#partner-verification .record").get_by_text("pending",exact=True).wait_for()
        self.assertTrue(state["kyc_uploaded"])
        self.assertEqual(page.locator('link[rel=manifest]').get_attribute("href"),"/worker/manifest.webmanifest")
        page.goto(self.url+"/professionals/")
        page.get_by_text("Your application is already on file.",exact=False).wait_for()
        self.assertEqual(page.locator("#partner-apply").count(),0)

    def test_recruitment_desk_create_revoke(self):
        page,state=self.setup_page("admin",390)
        page.goto(self.url+"/admin/")
        page.locator("[data-tab=recruitment]").click()
        form=page.locator("[data-recruit]")
        form.locator("[name=name]").fill("QA Candidate")
        form.locator("[name=email]").fill("qa@example.com")
        form.locator("[name=city]").fill("QA City")
        form.get_by_role("button",name="Create invitation").click()
        page.locator("[data-recruit-list] input").wait_for()
        self.assertIn("/professionals/?invite=",page.locator("[data-recruit-list] input").input_value())
        page.once("dialog",lambda d:d.accept())
        page.get_by_role("button",name="Revoke invitation").click()
        page.get_by_text("Invitation revoked.",exact=True).wait_for()
        self.assertEqual(state["invitations"][0]["status"],"revoked")

    def test_partner_landing_languages_and_safety(self):
        page,_=self.setup_page(width=320)
        page.goto(self.url+"/professionals/")
        page.locator("[data-language=hi]").click()
        self.assertEqual(page.locator(".partner-recruit-hero").get_attribute("lang"),"hi")
        self.assertEqual(page.locator(".partner-faq details").count(),7)
        self.assertTrue(page.evaluate("document.documentElement.scrollWidth<=innerWidth+1"))
        page.locator("[data-language=en]").click()
        page.get_by_text("Do I need paid training?",exact=True).click()
        self.assertTrue(page.locator(".partner-faq details[open]").is_visible())
        worker,state=self.setup_page("professional",390)
        worker.goto(self.url+"/worker/")
        worker.locator("[data-safety-form]").wait_for()
        self.assertEqual(worker.locator("#partner-safety a[href='tel:112']").count(),1)
        worker.locator("[data-safety-form] [name=kind]").select_option("harassment")
        worker.locator("[data-safety-form] textarea").fill("QA fictional safety incident")
        worker.get_by_role("button",name="Send safety report").click()
        worker.get_by_text("Report recorded.",exact=False).wait_for()
        self.assertEqual(len(state["safety_reports"]),1)
        worker.get_by_text("Professional safety: harassment",exact=True).wait_for()
        self.assertEqual(worker.locator("[data-shift-hours]").count(),5)

    def test_workforce_directory(self):
        page,_=self.setup_page("admin",390)
        page.goto(self.url+"/admin/")
        page.locator("[data-tab=workforce]").click()
        page.get_by_role("button",name="Plan shift").wait_for()
        page.get_by_role("button",name="Plan shift").click()
        page.get_by_role("button",name="Save planned shift").wait_for()
        self.assertTrue(page.evaluate("document.documentElement.scrollWidth<=innerWidth+1"))

    def test_worker_voluntary_offer(self):
        page,state=self.setup_page("professional",320)
        page.goto(self.url+"/worker/")
        panel=page.locator("#worker-offers")
        panel.get_by_role("button",name="Decline").wait_for()
        self.assertIn("QA City",panel.inner_text())
        self.assertIn("70.00",panel.inner_text())
        panel.get_by_role("button",name="Decline").click()
        panel.get_by_text("No new offers",exact=False).wait_for()
        self.assertTrue(state["offer_declined"])
        self.assertEqual(len(state["bookings"]),0)


    def test_no_implicit_city_and_inactive_locality(self):
        page,state=self.setup_page(width=320)
        state["no_zones"]=True
        page.goto(self.url+"/")
        price=page.locator("[data-service-price=hourly-help]")
        self.assertFalse(price.is_visible())
        self.assertNotIn("Kanpur",price.inner_text())
        page.goto(self.url+"/book/?service=hourly-help")
        page.locator("#checkout-pin").wait_for()
        self.assertFalse(page.locator("#booking-zone").is_visible())
        page.locator("#checkout-reason").get_by_text("enter your PIN",exact=False).wait_for()
        page.locator("#checkout-pin").fill("208027")
        page.locator("#check-booking-pin").click()
        page.locator("#checkout-reason").get_by_text("not taking online bookings",exact=False).wait_for()
        self.assertEqual(page.locator("#checkout-city").input_value(),"Kanpur")
        self.assertTrue(page.locator("#submit").is_disabled())
        self.assertIn("Est. ₹159.00",page.locator("#price").inner_text())
        self.assertEqual(len(state["bookings"]),0)
        page.locator("#checkout-next").click()
        self.assertIn("pin=208027",page.url)
        page.locator("#login").wait_for()
        self.assertTrue(page.locator('a[href="tel:+919889305803"]').count()>0)

    def test_checkout_signin_keeps_visit_details(self):
        page,state=self.setup_page(width=390)
        page.goto(self.url+"/book/")
        page.locator("#checkout-pin").fill("999998")
        page.locator("#check-booking-pin").click()
        page.locator("#price").get_by_text("₹120.00").wait_for()
        page.locator("#booking textarea[name=address]").fill("Fictional address entered before sign in")
        page.locator("#checkout-next").get_by_text("Sign in or create account").wait_for()
        page.locator("#checkout-next").click()
        self.assertTrue(page.locator("#login input[name=email]").evaluate("(el)=>document.activeElement===el"))
        page.locator("#login input[name=email]").fill("qa@example.test")
        page.locator("#login input[name=password]").fill("fixture-password")
        page.locator("#auth-submit").click()
        page.locator("#login").wait_for(state="detached")
        self.assertEqual(page.locator("#booking textarea[name=address]").input_value(),"Fictional address entered before sign in")
        self.assertEqual(page.locator("#booking-zone").input_value(),"z1")
        self.assertTrue(page.locator("#submit").is_enabled())
        self.assertEqual(len(state["bookings"]),0)

    def test_review_invitation_without_fake_ratings(self):
        page,state=self.setup_page(width=320)
        page.goto(self.url)
        self.assertFalse(page.locator(".testimonials").is_visible())
        self.assertEqual(page.locator("#testimonials .testimonial-card").count(),0)
        self.assertEqual(page.locator("#testimonials .review-stars").count(),0)
        self.assertEqual(page.locator(".review-invite").count(),0)
        self.assertTrue(page.evaluate("document.documentElement.scrollWidth <= innerWidth + 1"))

    def test_completed_visit_rating_dialog(self):
        page,state=self.setup_page("customer",320)
        state["bookings"].append({"id":"b-review","service_slug":"hourly-help","status":"completed","starts_at":"2027-01-01T10:00:00Z","total_paise":12000,"mode":"scheduled"})
        page.goto(self.url+"/account/")
        page.get_by_role("button",name="Rate visit").click()
        dialog=page.locator(".review-dialog")
        dialog.wait_for()
        self.assertEqual(dialog.locator('input[name=rating]:checked').count(),0)
        dialog.locator(".rating-options label").nth(3).click()
        self.assertEqual(dialog.locator('[data-rating-feedback]').inner_text(),"Satisfied")
        dialog.locator('textarea[name=comment]').fill("Synthetic feedback for browser testing")
        self.assertFalse(dialog.locator('input[name=publish]').is_checked())
        dialog.get_by_role("button",name="Submit feedback").click()
        dialog.get_by_text("Your feedback has been saved privately.",exact=False).wait_for()
        review=next(x for x in state["operations"] if x["action"]=="review")
        self.assertEqual(review["payload"]["rating"],4)
        self.assertEqual(review["payload"]["comment"],"Synthetic feedback for browser testing")
        dialog.get_by_role("button",name="Done").click()
        dialog.wait_for(state="detached")

    def test_verified_service_rating_scope_and_empty_state(self):
        page,state=self.setup_page(width=390)
        state["service_ratings"]=[{"service_slug":"bathroom","review_count":2,"average_rating":4.5},{"service_slug":"fridge","review_count":0,"average_rating":5}]
        state["testimonials"]=[{"service_slug":"bathroom","rating":4,"comment":"Bathroom test review","created_at":"2026-12-05T00:00:00Z"},{"service_slug":"hourly-help","rating":5,"comment":"Different service test review","created_at":"2026-12-05T00:00:00Z"}]
        page.goto(self.url)
        page.locator('[data-rating-service="bathroom"]',has_text='4.5 (2 reviews)').wait_for()
        self.assertFalse(page.locator('[data-rating-service="fridge"]').is_visible())
        page.goto(self.url+"/services/bathroom/")
        page.locator("#service-reviews").get_by_text("Bathroom test review").wait_for()
        self.assertNotIn("Different service",page.locator("#service-reviews").inner_text())
        self.assertEqual(page.locator("#service-reviews .testimonial-card").count(),1)
        page.goto(self.url+"/services/fridge/")
        self.assertFalse(page.locator(".service-review-section").is_visible())
        self.assertFalse(page.locator(".detail-copy .service-rating").is_visible())
        self.assertEqual(page.locator("#service-reviews .testimonial-card").count(),0)
        self.assertTrue(page.evaluate("document.documentElement.scrollWidth<=innerWidth+1"))

    def test_verified_review_display_and_support_footer(self):
        page,state=self.setup_page(width=320)
        state["testimonials"]=[{"rating":5,"comment":"Synthetic browser test review only","created_at":"2026-12-05T00:00:00Z"},{"rating":3,"comment":"Lower rated test feedback","created_at":"2026-12-05T00:00:00Z"}]
        page.goto(self.url)
        page.locator("#testimonials .testimonial-card").get_by_text("Synthetic browser test review only").wait_for()
        self.assertEqual(page.locator(".review-invite").count(),0)
        self.assertEqual(page.locator(".review-rating b").inner_text(),"5.0/5")
        self.assertNotIn("Lower rated test feedback",page.locator("#testimonials").inner_text())
        self.assertEqual(page.locator(".footer-contact a[href^='tel:']").count(),1)
        self.assertEqual(page.locator(".footer-contact a[href^='mailto:']").count(),1)
        self.assertTrue(page.evaluate("document.documentElement.scrollWidth <= innerWidth + 1"))
        page.goto(self.url+"/how-it-works/")
        page.locator(".phone-island").wait_for()
        page.locator('[data-guide="2"]').click()
        self.assertEqual(page.locator("[data-guide-title]").inner_text(),"Review & request")
        self.assertTrue(page.evaluate("document.documentElement.scrollWidth <= innerWidth + 1"))

    def test_compact_footer_and_faq_navigation(self):
        for width in (320,390,768,1440):
            page,_=self.setup_page(width=width)
            page.goto(self.url)
            footer=page.locator(".footer-contact")
            self.assertEqual(footer.locator("a.footer-contact-card").count(),3)
            self.assertEqual(footer.locator(".footer-contact-meta").inner_text(),"Support: +91 9889305803")
            for card in footer.locator("a.footer-contact-card").all():
                self.assertGreaterEqual(card.bounding_box()["height"],44)
            self.assertEqual(len({round(card.bounding_box()["y"]) for card in footer.locator("a.footer-contact-card").all()}),1)
            self.assertNotEqual(page.locator(".home-portrait picture").evaluate("(el)=>getComputedStyle(el).maskImage"),"none")
            self.assertEqual(page.locator("main details").filter(has=page.locator("summary").get_by_text("Can I cancel or reschedule a visit?",exact=True)).count(),1)
            page.goto(self.url+"/faq/")
            summaries=page.locator("main details>summary")
            self.assertEqual(summaries.count(),9)
            page.get_by_text("Can I cancel or reschedule a visit?",exact=True).click()
            self.assertTrue(page.locator("main details[open] a[href='/account/']").is_visible())
            page.get_by_text("What if my area is not available yet?",exact=True).click()
            self.assertTrue(page.locator("main details[open] a[href='/locality/']").is_visible())
            self.assertTrue(page.evaluate("document.documentElement.scrollWidth<=innerWidth+1"))
            footer.locator("a[href='/support/?callback=1']").click()
            page.wait_for_url("**/support/?callback=1")

    def test_approved_responsive_hero(self):
        for width in (320,390,768,1024,1440):
            page,_=self.setup_page(width=width)
            page.goto(self.url)
            img=page.locator(".home-portrait .hero-img")
            img.evaluate("(el)=>el.decode()")
            self.assertTrue(img.evaluate("(el)=>el.currentSrc.endsWith('/assets/professional-1fd821e8.avif')"))
            self.assertEqual(img.evaluate("(el)=>[el.naturalWidth,el.naturalHeight]"),[640,800])
            photo=page.locator(".home-portrait").bounding_box()
            copy=page.locator(".home-welcome").bounding_box()
            cards=page.locator(".quick-bookings").bounding_box()
            self.assertGreaterEqual(photo["height"],100,(width,photo))
            self.assertGreaterEqual(photo["width"],80,(width,photo))
            self.assertGreaterEqual(photo["x"],copy["x"]+copy["width"]-1)
            self.assertGreaterEqual(cards["y"],max(photo["y"]+photo["height"],copy["y"]+copy["height"])-2)
            self.assertTrue(page.evaluate("document.documentElement.scrollWidth <= innerWidth + 1"))
            self.assertEqual(page.locator(".quick-book").count(),2)
            self.assertIn("Reliable home help",page.locator(".home-welcome h1").inner_text())
            self.assertNotIn("forwhat",page.locator(".home-welcome h1").inner_text())

    def test_real_service_worker_retires_legacy_cache(self):
        page,_=self.setup_page(service_workers="allow")
        page.goto(self.url+"/assets/logo.svg")
        page.evaluate("""async()=>{const c=await caches.open('homehelp-static-v8');await c.put('/assets/style.css',new Response('body{font-family:serif}',{headers:{'Content-Type':'text/css'}}));}""")
        page.goto(self.url)
        page.wait_for_function("navigator.serviceWorker.controller !== null")
        page.wait_for_function("async()=>!(await caches.keys()).includes('homehelp-static-v8')")
        self.assertEqual(page.locator("html").evaluate("(el)=>getComputedStyle(el).getPropertyValue('--homehelp-ui-contract').trim()"),"3")
        self.assertTrue(page.evaluate("async()=> (await caches.keys()).some(k=>k.startsWith('homehelp-release-'))"))
        self.server.disconnect_path = "/book/?qa_transport_failure=1"
        try:
            page.goto(self.url+self.server.disconnect_path,wait_until="domcontentloaded")
            page.get_by_role("heading",name="You are offline").wait_for(timeout=10000)
            self.assertEqual(page.locator("#booking").count(),0)
        finally:
            self.server.disconnect_path = None
        page.goto(self.url+"/book/")
        page.locator("#booking").wait_for()


    def test_installed_hero_professional_prominence(self):
        for width in (320,360,390,430,768,1024):
            page,_=self.setup_page(width=width)
            page.add_init_script("Object.defineProperty(navigator,'standalone',{get:()=>true})")
            page.goto(self.url)
            hero=page.locator(".home-hero-grid")
            photo=page.locator(".home-portrait")
            img=photo.locator("img")
            img.evaluate("(el)=>el.decode()")
            media=photo.bounding_box()
            copy=page.locator(".home-welcome").bounding_box()
            cards=page.locator(".quick-bookings").bounding_box()
            self.assertGreaterEqual(media["width"],80,(width,media,copy))
            self.assertGreaterEqual(media["height"],media["width"]*1.2)
            self.assertGreaterEqual(media["x"],copy["x"]+copy["width"]-1)
            self.assertGreaterEqual(cards["y"],max(media["y"]+media["height"],copy["y"]+copy["height"])-2)
            self.assertEqual(img.evaluate("(el)=>getComputedStyle(el).objectFit"),"contain")
            self.assertEqual(img.evaluate("(el)=>[el.naturalWidth,el.naturalHeight]"),[640,800])
            self.assertTrue(page.evaluate("document.documentElement.scrollWidth<=innerWidth+1"))
            self.assertEqual(hero.locator(".quick-book").count(),2)

    def test_installed_media_visual_contract(self):
        for width,columns in ((320,2),(390,3),(768,4)):
            page,state=self.setup_page(width=width)
            page.add_init_script("Object.defineProperty(navigator,'standalone',{get:()=>true})")
            page.goto(self.url)
            hero=page.locator(".home-portrait img")
            hero.evaluate("(el)=>el.decode()")
            self.assertEqual(hero.evaluate("(el)=>getComputedStyle(el).objectFit"),"contain")
            grid=page.locator(".services-grid").first
            self.assertEqual(grid.evaluate("(el)=>getComputedStyle(el).gridTemplateColumns.split(' ').length"),columns)
            cards=grid.locator(".app-service-card")
            self.assertEqual(cards.count(),20)
            for card in cards.all():
                img=card.locator(".service-photo img")
                card.scroll_into_view_if_needed()
                img.evaluate("(el)=>el.decode()")
                self.assertTrue(img.evaluate("(el)=>el.clientWidth<=el.naturalWidth && el.naturalWidth>=300"))
                self.assertEqual(img.evaluate("(el)=>getComputedStyle(el).objectFit"),"contain")
            self.open_location(page)
            page.locator("#locality-pin").fill("999998")
            self.open_location(page)
            page.locator("#locality-check button").click()
            add=page.locator('[data-quick-add="bathroom"]')
            add.wait_for()
            photo=add.locator("..").locator(".service-photo")
            self.assertGreaterEqual(add.bounding_box()["y"],photo.bounding_box()["y"]+photo.bounding_box()["height"]-1)
            self.assertGreaterEqual(add.bounding_box()["height"],44)
            self.assertTrue(page.evaluate("document.documentElement.scrollWidth<=innerWidth+1"))
            page.goto(self.url+"/services/fridge/")
            img=page.locator(".detail-media img")
            img.evaluate("(el)=>el.decode()")
            self.assertTrue(img.evaluate("(el)=>el.clientWidth<=el.naturalWidth"))
            self.assertEqual(page.locator(".process-icon svg").count(),3)

    def test_hero_asset_error_fallback(self):
        page,_=self.setup_page(width=390)
        page.route("**/assets/professional-1fd821e8.avif",lambda r:r.fulfill(status=404,body="missing test image"))
        page.goto(self.url)
        hero=page.locator(".hero-img.hero-source-fallback")
        hero.wait_for()
        hero.evaluate("(el)=>el.decode()")
        self.assertTrue(hero.evaluate("(el)=>el.currentSrc.endsWith('/assets/professional.webp')"))
        self.assertTrue(hero.evaluate("(el)=>el.clientWidth<=el.naturalWidth+1"))

    def test_original_service_images(self):
        page,_=self.setup_page()
        page.goto(self.url)
        cards=page.locator(".services-grid .service")
        self.assertEqual(cards.count(),20)
        for card in cards.all():
            img=card.locator("img")
            card.scroll_into_view_if_needed()
            img.evaluate("(el)=>el.decode()")
            self.assertTrue(img.evaluate("(el)=>el.naturalWidth>=300 && el.naturalHeight>=240"))
            self.assertTrue("/assets/services/" in img.get_attribute("src"))
        self.assertEqual(len(set(cards.locator("img").evaluate_all("(els)=>els.map(e=>e.getAttribute('src'))"))),20)
        hero=page.locator(".hero-img")
        hero.evaluate("(el)=>el.decode()")
        self.assertGreaterEqual(hero.evaluate("(el)=>el.naturalWidth"),300)

    def test_local_static_burst(self):
        paths=["/","/services/","/assets/style.css","/src/app.js"]*25
        def load(path):
            with urlopen(self.url+path,timeout=10) as r:
                return r.status,len(r.read())
        with ThreadPoolExecutor(max_workers=8) as pool:
            result=list(pool.map(load,paths))
        self.assertTrue(all(status==200 and size>0 for status,size in result))

if __name__=="__main__": unittest.main()
