# ColdChain OS — Handover (Subham ke liye)

Yeh file isliye hai ki bina kisi developer ke bhi tu app chala sake. Sab kaam phone se ho jayega.

## Links
- App: https://coldchain.lexconv.com
- Super admin: https://coldchain.lexconv.com/admin
- Code: https://github.com/s44-star/coldchain-app
- Hosting: Vercel → project `coldchain-app-z971`
- Database: Supabase → SQL Editor
- E-mail: resend.com
- Payments: Razorpay dashboard

## Secrets kahan hain (value kabhi kisi ko mat bhejna)
Vercel → Settings → Environment Variables:
`NEXT_PUBLIC_SUPABASE_URL`, `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY`, `SUPABASE_SECRET_KEY`,
`NEXT_PUBLIC_SITE_URL`, `CRON_SECRET`, `RESEND_API_KEY`, `EMAIL_FROM`,
`NEXT_PUBLIC_RAZORPAY_KEY_ID`, `RAZORPAY_KEY_SECRET`, `RAZORPAY_WEBHOOK_SECRET`.
Koi bhi variable badlo → **Redeploy** zaroor karo.
`/admin/settings` pe dikhta hai kaunsa Set hai, kaunsa Missing.

## Razorpay theek hone ke baad (8 Dec tak)
1. ₹1 test: `/admin/plans` → Starter (India, ₹) → Monthly `1`, Setup `0` → Save →
   `/app/billing` → Choose Starter → pay → "Payment received" + invoice dikhna chahiye.
   Turant wapas `4999` / `9999` karo. Razorpay → Payments → Refund.
2. Business type Sole Proprietorship ho gaya → `/admin/settings` → seller (India) ka naam `LexConv` karo.
3. International approve → kuch nahi karna, dollar payment apne aap chalega.
   Ek $1 test card se karke refund kar dena (Starter ($) ka price thodi der `1` karke).
4. PayPal Razorpay me link hai → videshi customer ko checkout me apne aap dikhega.
5. Agar Razorpay **naya account** banane ko bole: naye account ki Live keys aur webhook
   (URL `https://coldchain.lexconv.com/api/webhooks/razorpay`, events `payment.captured`,
   `payment.failed`, `order.paid`) → Vercel ke 3 Razorpay variables badlo → Redeploy.
   Website me `coldchain.lexconv.com` add karna mat bhoolna.

## Jab tak Razorpay nahi chalta: customer se paisa kaise lo
Customer bank transfer / UPI tere account me kare → `/admin` → company kholo →
**"Record a payment received outside Razorpay"** → plan, period, amount, UTR → Save.
Plan chalu, invoice ban jayega. Pehle bank me paisa aaya hai, check kar lena (yeh undo nahi hota).

## Roz ke kaam
- **Price badalna:** `/admin/plans`. Purane paid customers pe asar nahi.
- **Trial badhana / company band-chalu / demo:** `/admin` → company → Actions.
- **Company delete:** `/admin` → company → Delete (paid invoice wali delete nahi hoti).
- **Trial ke din, data kitne mahine:** `/admin/settings`.
- **Kisne kya badla:** `/admin/activity` (poora platform), company owner ke liye `/app/settings/activity`.
- **Users dhundhna:** `/admin/users`.
- **Kisi ko super admin banana** (Supabase SQL, email badal ke):
  ```sql
  insert into public.platform_admins (user_id, note)
  select id, 'admin' from public.profiles where email = 'naam@example.com';
  ```

## Automation (Stage 10)
- **Zone ka "Wait before alerting":** zone kholo → limits → jaise `10` daalo. Door khulne ka 2-5 minute ka spike alert nahi banega.
- **Escalation:** Company page → "Alerts and automation" → minutes (default 15). Koi alert acknowledge na kare to owner/admin ko dobara email + phone.
- **Daily summary:** roz 08:00 baje email (owner, admin, manager). Wahi page pe on/off.
- **Escalation 2:** 60 min tak koi acknowledge na kare → poori team (viewer chhod ke).
- **Automatic incident:** critical alert 30 min tak resolve na ho → incident apne aap khulta hai.
- **Early warning:** temperature dheere-dheere limit ki taraf badh raha ho → limit cross hone se pehle "heading above" alert.
- **Maintenance reminder:** due date se 2 din pehle. Task complete → alert apne aap band.
- **Weekly summary:** har Monday 08:00.
- **Automation log:** `/admin/automation` — har 5 minute ki jaanch kab chali, kya kiya, koi error.
- Sab settings: Company → "Alerts and automation".
- **Door / bijli / paani sensor (Stage 12):** sensor register karte waqt type chuno (Door, Mains power, Water leak).
  Device bhejta hai `{"door_open": true}`, `{"power_ok": false}`, `{"water_leak": true}` — har interval pe.
  Door: zone me "Door open alert after (minutes)" (default 10). Bijli gayi / paani mila → turant Critical.
  Paani wala alert khud band nahi hota — koi jaake check kare aur Resolve kare.
- **SMS / WhatsApp chalu karna (Twilio):**
  1. twilio.com pe account → Console me **Account SID** aur **Auth Token**.
  2. SMS: ek number kharido (ya Messaging Service). India me SMS ke liye **DLT registration** zaroori hai
     (Jio/Airtel/Vi ke DLT portal pe business + message template) — 3-7 din lagte hain.
  3. WhatsApp: Twilio → Messaging → WhatsApp senders → apna business number connect karo (Meta approval),
     phir ek template banao: `ColdChain OS alert: {{1}}. Open: {{2}}` → approve hone pe uska **Content SID (HX…)**.
     Test ke liye Twilio ka WhatsApp Sandbox turant chalta hai.
  4. Vercel me daalo: `TWILIO_ACCOUNT_SID`, `TWILIO_AUTH_TOKEN` (Sensitive), `TWILIO_SMS_FROM`,
     `TWILIO_WHATSAPP_FROM` (jaise `whatsapp:+14155238886`), `TWILIO_WHATSAPP_CONTENT_SID` → Redeploy.
  5. `/admin/settings` me "SMS alerts" / "WhatsApp alerts" **Set** dikhna chahiye.
  Har user apne "Your account" me number (+91 ke saath) aur WhatsApp/SMS chunta hai.
- **Kharcha:** har SMS/WhatsApp ka Twilio paisa leta hai. Sirf critical + escalation jaate hain, isliye kam rahega.

## Pehle customer se pehle
- [ ] Supabase **Pro plan** ($25/month): daily backup, project kabhi pause nahi hoga.
- [ ] Signup / password-reset e-mail Resend se: Supabase → Authentication → **Emails → SMTP Settings**
      → Enable custom SMTP: Host `smtp.resend.com`, Port `465`, Username `resend`,
      Password = Resend me nayi API key (naam `supabase-auth`), Sender `no-reply@lexconv.com`,
      Sender name `ColdChain OS` → Save. Phir Authentication → **Rate Limits** → e-mails per hour `30`.
- [ ] Invoice pe tax wording CA se confirm (abhi "Not registered under GST").
- [ ] Terms / Privacy / Refund lawyer se ek baar padhwa lo.
- [ ] `/admin` se saari "CI smoke test company (delete me)" delete.

## Kuch toota to
- **Site nahi khul rahi:** Vercel → Deployments → pichhla "Ready" wala → ⋯ → **Promote to Production**
  (purana version wapas). Phir dekhna kya badla tha.
- **Error dekhna:** Vercel → project → Logs (filter: Error).
- **Alert e-mail nahi aa rahe:** `/admin/settings` me Resend + worker "Set" hai? Resend → Emails me status dekho.
- **Data galti se gaya:** Supabase Pro me Database → Backups → restore.

## Jo jaan-boojh ke nahi banaya (baad me chahiye to)
- Auto-renew aur renewal reminder e-mail (abhi har mahina/saal customer khud pay karta hai; period khatam hone pe app me 3 din ki warning dikhti hai, phir lock).
- SMS / WhatsApp alert (abhi e-mail + app).
- 24 mahine se purani readings ki report (data hourly summary me rakha hai).
