# Louest Cardio · WhatsApp Cloud API

The demo is in simulation mode. Keep live_owner NULL for all demo users. Only a server administrator can approve a dedicated test account, with consent and controlled recipients. Never enable the shared demo for patient traffic. The local mode only previews. The scheduler runs every minute on cloud accounts.

## Meta setup
1. Use Meta Developers to configure a WhatsApp test sender and verify a controlled recipient. Do not migrate an existing mobile number for a test.
2. In Supabase Edge Function Secrets set CARDIO_META_PHONE_ID (numeric phone number ID), CARDIO_META_TOKEN (business messaging access token), CARDIO_META_APP_SECRET (app secret) and CARDIO_META_VERIFY_TOKEN (new private random verification value). Keep these out of Git, browsers and chat. Optional CARDIO_META_VERSION defaults to v27.0.
3. Subscribe the WABA to the app and configure the messages field with https://jfyisxycvmzofbqxjjrg.supabase.co/functions/v1/cardio-meta-hook and the same verification value. Signed delivery callbacks only. Replies do not change appointments.
4. Create Utility templates in fr and ar, with two positional body variables in order, date and time. Defaults are below. Optional Edge secret overrides CARDIO_META_{BOOKING,REMINDER,MOVE,CANCEL}_{FR,AR} contain approved template names, not IDs. Use a separate test sender with approved templates before any pilot.

| Name | fr | ar |
| --- | --- | --- |
| cardio_booking | Votre rendez-vous du {{1}} à {{2}} est confirmé. | تم تأكيد موعدكم يوم {{1}} على الساعة {{2}}. |
| cardio_reminder | Rappel de votre rendez-vous du {{1}} à {{2}}. Merci de prévenir en cas d’empêchement. | نذكركم بموعدكم يوم {{1}} على الساعة {{2}}. يرجى إبلاغنا في حال تعذر الحضور. |
| cardio_move | Votre rendez-vous a été déplacé au {{1}} à {{2}}. Merci. | تم تغيير موعدكم إلى يوم {{1}} على الساعة {{2}}. شكراً لكم. |
| cardio_cancel | Votre rendez-vous du {{1}} à {{2}} est annulé. | تم إلغاء موعدكم يوم {{1}} على الساعة {{2}}. |

## Operations
Meta handles WhatsApp. SMS uses CARDIO_TWILIO_SID, CARDIO_TWILIO_TOKEN and CARDIO_SMS_FROM. Fallback requires an explicit failure in the active time window and separate consent. Uncertain submissions are never replayed. SMS statuses are polled for up to 24 hours. WhatsApp delivery uses signed callbacks. Simulated jobs are never replayed. The journal displays the last 200 attempts. A pending result means accepted, not delivered. All tests used fictitious data.

For a controlled pilot, first verify that the dedicated account has only approved test numbers, no pending events, and no shared access. Admin approval uses louest_cardio.dispatch_config.live_owner. Revert to NULL to disable dispatch. Never grant table access to browser clients.
