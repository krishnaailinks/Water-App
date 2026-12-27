import { timingSafeEqual } from "node:crypto";

type Env = (key: string) => string | undefined;
type Send = (url: string, init: RequestInit) => Promise<Response>;
type Reminder = {
  id: string;
  customer_name: string;
  phone_e164: string;
  product_name: string;
  part_name: string;
};
type Outcome = {
  status: "sent" | "failed" | "unknown";
  messageId?: string;
  error?: string;
  pause?: boolean;
};

// The claim RPC selects opted-in rows only and omits the flag. Reject
// contradictory data and malformed recipients before removing the "+".
function validClaim(value: unknown): value is Reminder {
  if (!value || typeof value !== "object") return false;
  const row = value as Record<string, unknown>;
  return (!("opt_in" in row) || row.opt_in === true) &&
    typeof row.phone_e164 === "string" && /^\+91[6-9]\d{9}$/.test(row.phone_e164) &&
    [row.id, row.customer_name, row.product_name, row.part_name].every((field) =>
      typeof field === "string" && field.trim().length > 0
    );
}

function authorized(req: Request, secret: string | undefined): boolean {
  if (!secret || secret.length < 32) return false;
  const bytes = new TextEncoder();
  const actual = bytes.encode(req.headers.get("x-reminder-token") ?? "");
  const expected = bytes.encode(secret);
  return actual.length === expected.length && timingSafeEqual(actual, expected);
}

// All routing and credentials come from server secrets. The trigger request
// cannot supply a phone number, template, endpoint or Supabase query.
function configuration(env: Env) {
  // A self-hosted runtime can inject an internal HTTP URL. Never transmit
  // privileged credentials over that link. An invalid override must fail closed.
  const url = env("REMINDER_GATEWAY_URL") ?? env("SUPABASE_URL")?.replace(/\/$/, "");
  const serviceKey = JSON.parse(env("SUPABASE_SECRET_KEYS") || "{}").default ||
    env("SUPABASE_SERVICE_ROLE_KEY");
  const token = env("WA_ACCESS_TOKEN");
  const phoneId = env("WA_PHONE_NUMBER_ID");
  const version = env("WA_GRAPH_VERSION");
  const template = env("WA_TEMPLATE_NAME");
  const language = env("WA_TEMPLATE_LANGUAGE");
  if (
    !url || url.length > 261 ||
    !/^https:\/\/(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$/.test(url) ||
    /\.(?:local|localhost|internal|lan|home\.arpa)$/.test(url) || !serviceKey ||
    !token || !/^[\x21-\x7e]+$/.test(token) ||
    !phoneId || !/^\d+$/.test(phoneId) ||
    !version || !/^v\d+\.\d+$/.test(version) ||
    !template || !/^[a-z0-9_]+$/.test(template) ||
    !language || !/^[a-z]{2,3}(_[A-Z]{2})?$/.test(language)
  ) throw new Error("Incomplete worker configuration");
  const dbHeaders: Record<string, string> = {
    apikey: serviceKey,
    "Content-Type": "application/json",
  };
  if (!serviceKey.startsWith("sb_secret_")) {
    dbHeaders.Authorization = "Bearer " + serviceKey;
  }
  return {
    rpcUrl: url + "/rest/v1/rpc/",
    dbHeaders,
    messagesUrl: "https://graph.facebook.com/" + version + "/" + phoneId + "/messages",
    token,
    template,
    language,
  };
}

type Config = ReturnType<typeof configuration>;

async function sendTemplate(job: Reminder, config: Config, send: Send): Promise<Outcome> {
  const uncertain: Outcome = {
    status: "unknown",
    error: "Check WhatsApp before rescheduling",
    pause: true,
  };
  try {
    const response = await send(config.messagesUrl, {
      method: "POST",
      redirect: "error",
      signal: AbortSignal.timeout(8000),
      headers: {
        Authorization: "Bearer " + config.token,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        messaging_product: "whatsapp",
        recipient_type: "individual",
        to: job.phone_e164.slice(1),
        type: "template",
        template: {
          name: config.template,
          language: { code: config.language },
          components: [{
            type: "body",
            parameters: [job.customer_name, job.product_name, job.part_name]
              .map((text) => ({ type: "text", text })),
          }],
        },
      }),
    });
    const body = await response.json();
    const messageId = body?.messages?.[0]?.id;
    if (response.ok && typeof messageId === "string" && messageId.startsWith("wamid.")) {
      // Provider acceptance is not proof of handset delivery.
      return { status: "sent", messageId };
    }
    if (
      response.status >= 400 && response.status < 500 &&
      response.status !== 408 && Number.isInteger(body?.error?.code)
    ) {
      return {
        status: "failed",
        error: "WhatsApp error " + body.error.code,
        pause: true,
      };
    }
  } catch {
    // Even a timed-out POST may have reached the provider. Do not replay it.
  }
  return uncertain;
}

export async function handleDispatch(req: Request, env: Env, send: Send): Promise<Response> {
  if (req.method !== "POST") return new Response(null, { status: 405 });
  if (!authorized(req, env("REMINDER_CRON_SECRET"))) {
    return new Response(null, { status: 401 });
  }
  if (env("REMINDER_SEND_ENABLED") !== "true") {
    return Response.json({ enabled: false });
  }

  try {
    const config = configuration(env);
    const rpc = async (name: string, args: Record<string, unknown>) => {
      const response = await send(config.rpcUrl + name, {
        method: "POST",
        headers: config.dbHeaders,
        redirect: "error",
        signal: AbortSignal.timeout(4000),
        body: JSON.stringify(args),
      });
      if (!response.ok) throw new Error("Database RPC failed");
      return response.json();
    };
    const counts = { sent: 0, failed: 0, unknown: 0 };
    const start = Date.now();
    for (let i = 0; i < 25 && Date.now() - start < 35000; i++) {
      const jobs = await rpc("claim_replacement_reminder", {});
      if (!Array.isArray(jobs) || jobs.length > 1) throw new Error("Invalid claim");
      if (!jobs.length) break;
      const job = jobs[0];
      if (!validClaim(job)) throw new Error("Invalid reminder");
      const result = await sendTemplate(job, config, send);
      const recorded = await rpc("finish_replacement_reminder", {
        p_id: job.id,
        p_status: result.status,
        p_message_id: result.messageId ?? null,
        p_error: result.error ?? null,
      });
      if (recorded !== true) throw new Error("Send state changed");
      counts[result.status]++;
      if (result.pause) break;
    }
    return Response.json(counts, { status: counts.failed || counts.unknown ? 502 : 200 });
  } catch {
    // Return no provider payloads, credentials, recipient data or exception strings.
    return Response.json({ error: "Worker unavailable" }, { status: 503 });
  }
}
