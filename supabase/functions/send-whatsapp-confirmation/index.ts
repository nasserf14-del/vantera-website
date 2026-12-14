const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const json = (body: Record<string, unknown>, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);

  let requestId = "";
  try {
    const body = await req.json();
    requestId = String(body?.request_id ?? "");
  } catch {
    return json({ error: "Invalid JSON body" }, 400);
  }

  // The UUID is generated before the public form inserts the row. No customer
  // data is returned by this endpoint; the service-role key stays server-side.
  if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(requestId)) {
    return json({ error: "Invalid request_id" }, 400);
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!supabaseUrl || !serviceKey) return json({ error: "Server database configuration missing" }, 500);

  const restHeaders = {
    apikey: serviceKey,
    Authorization: `Bearer ${serviceKey}`,
    "Content-Type": "application/json",
  };
  const rowUrl = `${supabaseUrl}/rest/v1/requests?id=eq.${requestId}&select=id,customer,phone,product,whatsapp_consent,whatsapp_notification_status`;
  const rowResponse = await fetch(rowUrl, { headers: restHeaders });
  if (!rowResponse.ok) return json({ error: "Could not load request" }, 502);
  const rows = await rowResponse.json();
  const order = rows?.[0];
  if (!order) return json({ status: "not_found" }, 404);
  if (order.whatsapp_consent !== true) return json({ status: "consent_missing" }, 200);
  if (order.whatsapp_notification_status === "sent") return json({ status: "already_sent" }, 200);
  if (order.whatsapp_notification_status === "sending") return json({ status: "already_processing" }, 200);

  const accessToken = Deno.env.get("WHATSAPP_ACCESS_TOKEN");
  const phoneNumberId = Deno.env.get("WHATSAPP_PHONE_NUMBER_ID");
  const templateName = Deno.env.get("WHATSAPP_TEMPLATE_NAME");
  const templateLanguage = Deno.env.get("WHATSAPP_TEMPLATE_LANGUAGE") || "ar";
  const apiVersion = Deno.env.get("WHATSAPP_API_VERSION");

  if (!accessToken || !phoneNumberId || !templateName || !apiVersion) {
    await fetch(`${supabaseUrl}/rest/v1/requests?id=eq.${requestId}`, {
      method: "PATCH",
      headers: { ...restHeaders, Prefer: "return=minimal" },
      body: JSON.stringify({ whatsapp_notification_status: "not_configured" }),
    });
    return json({ status: "not_configured" }, 200);
  }

  // Atomically claim this request so repeated calls cannot send duplicate messages.
  const claimUrl = `${supabaseUrl}/rest/v1/requests?id=eq.${requestId}&whatsapp_notification_status=in.(pending,not_configured,failed)`;
  const claim = await fetch(claimUrl, {
    method: "PATCH",
    headers: { ...restHeaders, Prefer: "return=representation" },
    body: JSON.stringify({ whatsapp_notification_status: "sending" }),
  });
  if (!claim.ok) return json({ error: "Could not claim notification" }, 502);
  const claimed = await claim.json();
  if (!claimed?.length) return json({ status: "already_processing" }, 200);

  const recipient = String(order.phone ?? "").replace(/\D/g, "");
  if (recipient.length < 8 || recipient.length > 15) {
    await fetch(`${supabaseUrl}/rest/v1/requests?id=eq.${requestId}`, {
      method: "PATCH", headers: { ...restHeaders, Prefer: "return=minimal" },
      body: JSON.stringify({ whatsapp_notification_status: "failed" }),
    });
    return json({ status: "invalid_phone" }, 200);
  }

  const messageUrl = `https://graph.facebook.com/${apiVersion}/${phoneNumberId}/messages`;
  const messagePayload = {
    messaging_product: "whatsapp",
    recipient_type: "individual",
    to: recipient,
    type: "template",
    template: {
      name: templateName,
      language: { code: templateLanguage },
      components: [{
        type: "body",
        parameters: [
          { type: "text", text: String(order.customer || "عميل VANTERA").slice(0, 80) },
          { type: "text", text: String(order.product || "طلبك").slice(0, 120) },
        ],
      }],
    },
  };

  const sendResponse = await fetch(messageUrl, {
    method: "POST",
    headers: { Authorization: `Bearer ${accessToken}`, "Content-Type": "application/json" },
    body: JSON.stringify(messagePayload),
  });
  const sendResult = await sendResponse.json().catch(() => ({}));

  if (!sendResponse.ok) {
    await fetch(`${supabaseUrl}/rest/v1/requests?id=eq.${requestId}`, {
      method: "PATCH", headers: { ...restHeaders, Prefer: "return=minimal" },
      body: JSON.stringify({ whatsapp_notification_status: "failed" }),
    });
    return json({ status: "failed", provider_error: sendResult?.error?.message || "WhatsApp API error" }, 502);
  }

  const messageId = sendResult?.messages?.[0]?.id ?? null;
  await fetch(`${supabaseUrl}/rest/v1/requests?id=eq.${requestId}`, {
    method: "PATCH", headers: { ...restHeaders, Prefer: "return=minimal" },
    body: JSON.stringify({
      whatsapp_notification_status: "sent",
      whatsapp_message_id: messageId,
      whatsapp_notified_at: new Date().toISOString(),
    }),
  });

  return json({ status: "sent" }, 200);
});