import type { Metadata } from "next";
import { LegalLayout } from "@/components/legal/LegalLayout";

export const metadata: Metadata = { title: "Terms of Use" };

/**
 * Template terms for a self-hosted OpenDM instance. Operators:
 * replace the bracketed placeholders and have this reviewed for
 * your jurisdiction before serving other people.
 */
export default function TermsPage() {
  return (
    <LegalLayout title="Terms of Use" subtitle="Terms for using this OpenDM instance.">
      <section>
        <h2>The service</h2>
        <p>
          This instance of OpenDM (open-source software, MIT licensed) is operated by
          [operator name]. It automates Instagram/Facebook comment-to-DM replies through
          the operator&apos;s own Meta app.
        </p>
      </section>
      <section>
        <h2>Acceptable use</h2>
        <ul className="list-disc space-y-1 pl-5">
          <li>Only connect accounts you own or are authorised to manage.</li>
          <li>Comply with Meta&apos;s platform terms and messaging policies, including the 24-hour messaging window.</li>
          <li>No spam, deceptive content, or messaging people who have opted out.</li>
        </ul>
      </section>
      <section>
        <h2>Availability</h2>
        <p>
          The software is provided &quot;as is&quot;, without warranty of any kind, as stated in
          the MIT license. The operator may suspend access that puts connected accounts
          or the Meta app at risk.
        </p>
      </section>
      <section>
        <h2>Contact</h2>
        <p>Questions about this instance: [operator email].</p>
      </section>
    </LegalLayout>
  );
}
