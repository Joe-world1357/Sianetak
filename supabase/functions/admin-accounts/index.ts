// Creates administrator accounts. This is the only code that uses the service-role key, and it
// runs on Supabase, never in the app.
//
//   POST { action: "setup",  name, phone, email, password, code }  first administrator; needs the
//                                                                  ADMIN_SETUP_CODE secret and no
//                                                                  administrator yet
//   POST { action: "create", name, phone, email, password }        an administrator adds another
//                                                                  (Authorization: their session)
//
// The account gets app_metadata.role = "admin" (clients cannot write app_metadata); the database
// trigger then creates the admin profile and, for setup, refuses if an administrator exists.
import { createClient } from "npm:@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const reply = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });
const fail = (code: string, status: number) => reply(status, { code, status });

const strongPassword = (p: string) =>
  p.length >= 8 && p.length <= 128 && /[A-Za-z؀-ۿ]/.test(p) && /[0-9٠-٩]/.test(p);

function normalizePhone(raw: string): string | null {
  const digits = raw
    .replace(/[٠-٩]/g, (d) => String(d.charCodeAt(0) - 0x0660))
    .replace(/[۰-۹]/g, (d) => String(d.charCodeAt(0) - 0x06f0))
    .replace(/[\s\-().+]/g, "");
  const m = /^(?:0020|20|0)?(1[0125]\d{8})$/.exec(digits);
  return m ? `+20${m[1]}` : null;
}

// Constant-time comparison for the setup code.
function sameText(a: string, b: string): boolean {
  const x = new TextEncoder().encode(a);
  const y = new TextEncoder().encode(b);
  let diff = x.length ^ y.length;
  for (let i = 0; i < Math.max(x.length, y.length); i++) diff |= (x[i] ?? 0) ^ (y[i] ?? 0);
  return diff === 0;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return fail("NOT_FOUND", 404);

  const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  let body: Record<string, unknown>;
  try {
    body = await req.json();
  } catch {
    return fail("VALIDATION_FAILED", 400);
  }
  const action = String(body.action ?? "");
  let createdBy: string | null = null;

  if (action === "setup") {
    const expected = Deno.env.get("ADMIN_SETUP_CODE") ?? "";
    if (!expected || !sameText(String(body.code ?? ""), expected)) return fail("FORBIDDEN", 403);
    const { data: hasAdmin, error } = await admin.rpc("api", { op: "hasAdmin", args: {} });
    if (error) return fail("INTERNAL", 500);
    if (hasAdmin === true) return fail("ADMIN_EXISTS", 409);
  } else if (action === "create") {
    const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
    const { data: caller } = await admin.auth.getUser(token);
    if (!caller?.user) return fail("UNAUTHENTICATED", 401);
    const { data: profile } = await admin
      .from("profiles").select("role, disabled").eq("id", caller.user.id).maybeSingle();
    if (profile?.role !== "admin" || profile.disabled) return fail("FORBIDDEN", 403);
    createdBy = caller.user.id;
  } else {
    return fail("VALIDATION_FAILED", 400);
  }

  const name = String(body.name ?? "").trim();
  const email = String(body.email ?? "").trim().toLowerCase();
  const password = String(body.password ?? "");
  const phone = normalizePhone(String(body.phone ?? ""));
  if (name.length < 2 || name.length > 80) return fail("VALIDATION_FAILED", 400);
  if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)) return fail("INVALID_EMAIL", 422);
  if (!phone) return fail("INVALID_PHONE", 422);
  if (!strongPassword(password)) return fail("WEAK_PASSWORD", 422);

  const { data: taken } = await admin.from("profiles").select("id").eq("phone", phone).maybeSingle();
  if (taken) return fail("PHONE_TAKEN", 409);

  const { data, error } = await admin.auth.admin.createUser({
    email,
    password,
    email_confirm: true,
    user_metadata: { name, phone },
    app_metadata: { role: "admin", ...(createdBy ? { created_by: createdBy } : {}) },
  });
  if (error || !data.user) {
    const msg = `${error?.code ?? ""} ${error?.message ?? ""}`;
    if (/email_exists|already been registered|already registered/i.test(msg)) return fail("EMAIL_TAKEN", 409);
    if (/ADMIN_EXISTS/.test(msg)) return fail("ADMIN_EXISTS", 409);
    if (/PHONE_TAKEN/.test(msg)) return fail("PHONE_TAKEN", 409);
    console.error("createUser failed", error);
    return fail("INTERNAL", 500);
  }
  return reply(200, {
    id: data.user.id, name, phone, email, role: "admin", accountRole: "admin", roles: ["admin"],
  });
});
