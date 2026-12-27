// deno test supabase/tests/reminder_worker_test.ts
// No network or environment permissions. Every HTTP request is intercepted.
import assert from "node:assert/strict";
import { handleDispatch } from "../functions/send-replacement-reminders/worker.ts";

const token = "TEST-ONLY-".repeat(4);
const settings: Record<string, string> = {
  REMINDER_CRON_SECRET: token,
  REMINDER_SEND_ENABLED: "true",
  SUPABASE_URL: "https://test.supabase.co",
  SUPABASE_SECRET_KEYS: JSON.stringify({ default: "sb_secret_fake" }),
  WA_ACCESS_TOKEN: "test-access-token",
  WA_PHONE_NUMBER_ID: "123456",
  WA_GRAPH_VERSION: "v25.0",
  WA_TEMPLATE_NAME: "maintenance_test",
  WA_TEMPLATE_LANGUAGE: "en_US",
};
const job = {
  id: "test-job",
  customer_name: "Example Customer",
  product_name: "Test RO",
  part_name: "Carbon filter",
  phone_e164: "+916000000000",
};
const request = (value = token) =>
  new Request("https://worker.invalid", {
    method: "POST",
    headers: { "x-reminder-token": value },
    body: JSON.stringify({ to: "other" }),
  });
const env = (key: string) => settings[key];

Deno.test("requires POST and scheduler token, and fails closed before claiming jobs", async () => {
  let calls = 0;
  const ignore = () => {
    calls++;
    return Promise.resolve(Response.json([]));
  };
  assert.equal(
    (await handleDispatch(new Request("https://worker.invalid"), env, ignore)).status,
    405,
  );
  for (const badToken of ["", "x".repeat(token.length), "public"]) {
    assert.equal((await handleDispatch(request(badToken), env, ignore)).status, 401);
  }
  assert.equal((await handleDispatch(request(), () => undefined, ignore)).status, 401);
  const off = (key: string) => key === "REMINDER_SEND_ENABLED" ? "false" : env(key);
  assert.deepEqual(await (await handleDispatch(request(), off, ignore)).json(), { enabled: false });
  const unset = (key: string) => key === "WA_TEMPLATE_NAME" ? undefined : env(key);
  assert.equal((await handleDispatch(request(), unset, ignore)).status, 503);
  assert.equal(calls, 0);
});

Deno.test("empty queue never contacts WhatsApp", async () => {
  const urls: string[] = [];
  const response = await handleDispatch(request(), env, (url) => {
    urls.push(url);
    return Promise.resolve(Response.json([]));
  });
  assert.deepEqual(urls, ["https://test.supabase.co/rest/v1/rpc/claim_replacement_reminder"]);
  assert.deepEqual(await response.json(), { sent: 0, failed: 0, unknown: 0 });
});

Deno.test("self-hosted worker requires an approved HTTPS gateway for an internal HTTP runtime", async () => {
  const origin = "https://mobile-api.example.com";
  const config = (gateway?: string) => (key: string) => {
    if (key === "SUPABASE_URL") return "http://kong:8000";
    if (key === "REMINDER_GATEWAY_URL") return gateway;
    if (key === "SUPABASE_SECRET_KEYS") return undefined;
    if (key === "SUPABASE_SERVICE_ROLE_KEY") return "synthetic-role";
    return env(key);
  };
  const calls: string[] = [];
  const send = (url: string, options: RequestInit) => {
    calls.push(url);
    assert.equal(options.redirect, "error");
    assert.equal(new Headers(options.headers).get("authorization"), "Bearer synthetic-role");
    return Promise.resolve(Response.json([]));
  };
  for (const invalid of [undefined, "", "http://mobile-api.example.com", "https://127.0.0.1",
    "https://kong.local", "https://user@mobile-api.example.com", origin + ":8000", origin + "/other",
    origin + "?q=1", origin + "#fragment"]) {
    assert.equal((await handleDispatch(request(), config(invalid), send)).status, 503);
  }
  assert.deepEqual(calls, []);
  assert.equal((await handleDispatch(request(), config(origin), send)).status, 200);
  assert.deepEqual(calls,[origin + "/rest/v1/rpc/claim_replacement_reminder"]);
});

Deno.test("invalid WhatsApp settings leave the queue untouched", async () => {
  for (const [name, value] of [
    ["WA_ACCESS_TOKEN", " "],
    ["WA_ACCESS_TOKEN", "token\n"],
    ["WA_PHONE_NUMBER_ID", "123/other"],
    ["WA_GRAPH_VERSION", "latest"],
    ["WA_TEMPLATE_NAME", "Filter change"],
    ["WA_TEMPLATE_LANGUAGE", "en-US"],
  ]) {
    const config = (key: string) => key === name ? value : env(key);
    let calls = 0;
    const response = await handleDispatch(request(), config, () => {
      calls++;
      return Promise.resolve(Response.json([]));
    });
    assert.equal(calls, 0, name);
    assert.equal(response.status, 503);
    assert.deepEqual(await response.json(), { error: "Worker unavailable" });
  }
});

Deno.test("inconsistent claims cannot trigger a provider request", async () => {
  for (const invalid of [
    { ...job, phone_e164: "916000000000" },
    { ...job, phone_e164: "+910000000000" },
    { ...job, part_name: null },
    { ...job, customer_name: "  " },
    { ...job, opt_in: false },
  ]) {
    const urls: string[] = [];
    const response = await handleDispatch(request(), env, (url) => {
      urls.push(url);
      return Promise.resolve(Response.json([invalid]));
    });
    assert.deepEqual(urls, [settings.SUPABASE_URL + "/rest/v1/rpc/claim_replacement_reminder"]);
    assert.equal(response.status, 503);
    assert.deepEqual(await response.json(), { error: "Worker unavailable" });
  }
});

async function dispatch(provider: () => Response, finishOk = true) {
  let claimed = 0;
  const posts: Array<{ url: string; headers: Headers; data: unknown }> = [];
  const outcomes: Array<Record<string, unknown>> = [];
  const response = await handleDispatch(request(), env, (url, init) => {
    const data = JSON.parse(String(init.body));
    const headers = new Headers(init.headers);
    if (url.startsWith(settings.SUPABASE_URL + "/rest/v1/rpc/")) {
      assert.equal(headers.get("apikey"), "sb_secret_fake");
      assert.equal(headers.get("Authorization"), null);
      if (url.endsWith("/claim_replacement_reminder")) {
        return Promise.resolve(Response.json(claimed++ === 0 ? [job] : []));
      }
      if (url.endsWith("/finish_replacement_reminder")) {
        outcomes.push(data);
        return Promise.resolve(Response.json(finishOk, { status: finishOk ? 200 : 503 }));
      }
    }
    posts.push({ url, headers, data });
    return Promise.resolve(provider());
  });
  assert.equal(posts.length, 1);
  assert.equal(outcomes.length, 1);
  const text = await response.text();
  for (
    const sensitive of [
      job.customer_name,
      job.phone_e164.slice(1),
      job.id,
      settings.WA_ACCESS_TOKEN,
      token,
    ]
  ) {
    assert(!text.includes(sensitive));
    assert(!JSON.stringify(outcomes).includes(job.customer_name));
  }
  return {
    post: posts[0],
    outcome: outcomes[0],
    status: response.status,
    counts: JSON.parse(text),
    claimed,
  };
}
Deno.test("one approved template for the database customer, then records provider acceptance", async () => {
  const { post, outcome, counts, status } = await dispatch(() =>
    Response.json({ messages: [{ id: "wamid.123" }] })
  );
  assert.equal(status, 200);
  assert.deepEqual(counts, { sent: 1, failed: 0, unknown: 0 });
  assert.equal(post.url, "https://graph.facebook.com/v25.0/123456/messages");
  assert.equal(post.headers.get("Authorization"), "Bearer test-access-token");
  assert.equal(post.headers.get("apikey"), null);
  assert.deepEqual(post.data, {
    messaging_product: "whatsapp",
    recipient_type: "individual",
    to: "916000000000",
    type: "template",
    template: {
      name: "maintenance_test",
      language: { code: "en_US" },
      components: [{
        type: "body",
        parameters: [job.customer_name, job.product_name, job.part_name].map((text) => ({
          type: "text",
          text,
        })),
      }],
    },
  });
  assert.deepEqual(outcome, {
    p_id: job.id,
    p_status: "sent",
    p_message_id: "wamid.123",
    p_error: null,
  });
});

Deno.test("explicit Meta rejection stores only a numeric code and pauses this batch", async () => {
  const result = await dispatch(() =>
    Response.json({ error: { code: 132001, message: job.customer_name } }, { status: 400 })
  );
  assert.equal(result.status, 502);
  assert.equal(result.claimed, 1);
  assert.deepEqual(result.outcome, {
    p_id: job.id,
    p_status: "failed",
    p_message_id: null,
    p_error: "WhatsApp error 132001",
  });
});

Deno.test("uncertain outcomes never trigger a second POST", async () => {
  for (
    const provider of [
      () => {
        throw new Error(job.customer_name);
      },
      () => Response.json({ error: { code: 123 } }, { status: 503 }),
      () => Response.json({ messages: [] }),
      () => new Response("bad response"),
    ]
  ) {
    const result = await dispatch(provider);
    assert.equal(result.status, 502);
    assert.equal(result.claimed, 1);
    assert.equal(result.outcome.p_status, "unknown");
    assert.equal(result.outcome.p_message_id, null);
  }
});

Deno.test("post-send database outage never triggers a second POST", async () => {
  const result = await dispatch(() => Response.json({ messages: [{ id: "wamid.123" }] }), false);
  assert.equal(result.status, 503);
  assert.equal(result.claimed, 1);
});

Deno.test("bounded work per timer invocation", async () => {
  let sends = 0;
  const response = await handleDispatch(request(), env, (url) => {
    if (url.endsWith("/claim_replacement_reminder")) {
      return Promise.resolve(Response.json([{ ...job, id: String(sends) }]));
    }
    if (url.endsWith("/finish_replacement_reminder")) return Promise.resolve(Response.json(true));
    sends++;
    return Promise.resolve(Response.json({ messages: [{ id: "wamid." + sends }] }));
  });
  assert.equal(sends, 25);
  assert.equal(response.status, 200);
});
