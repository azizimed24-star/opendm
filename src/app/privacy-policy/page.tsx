import type { Metadata } from "next";
import { LegalLayout } from "@/components/legal/LegalLayout";

export const metadata: Metadata = { title: "Privacy Policy" };

/**
 * Template privacy policy for a self-hosted OpenDM instance.
 * Operators: replace the bracketed placeholders with your own
 * details and have this reviewed for your jurisdiction before
 * serving other people.
 */
export default function PrivacyPolicyPage() {
  return (
    <LegalLayout title="Privacy Policy" subtitle="How this OpenDM instance handles data.">
      <section>
        <h2>Who runs this instance</h2>
        <p>
          This is a self-hosted OpenDM instance operated by [operator name]. OpenDM is
          open-source software; the operator of this instance — not the OpenDM project —
          is responsible for the data processed here. Contact: [operator email].
        </p>
      </section>
      <section>
        <h2>What data is processed</h2>
        <ul className="list-disc space-y-1 pl-5">
          <li>Account data for people who sign in to this console (email address, via Supabase Auth).</li>
          <li>Instagram/Facebook account identifiers and access tokens for connected accounts. Tokens are encrypted at rest.</li>
          <li>Comment and message content needed to run automations you configure (keywords, DM text, delivery status).</li>
          <li>Operational logs needed to debug delivery failures.</li>
        </ul>
      </section>
      <section>
        <h2>How it is used</h2>
        <p>
          Data is used only to operate the automations configured on this instance:
          receiving Meta webhooks, matching keywords, sending DMs and follow-ups, and
          honouring opt-outs. Data is not sold.
        </p>
      </section>
      <section>
        <h2>Processors</h2>
        <p>
          This instance relies on Meta (Instagram/Facebook APIs), Supabase (database and
          auth), and the hosting provider chosen by the operator. Each processes data
          under its own terms.
        </p>
      </section>
      <section>
        <h2>Your choices</h2>
        <p>
          Message recipients can opt out at any time by replying with an opt-out keyword
          configured by the operator. Account owners can disconnect Instagram/Facebook
          accounts in Settings, and can request deletion via the data deletion page.
        </p>
      </section>
    </LegalLayout>
  );
}
