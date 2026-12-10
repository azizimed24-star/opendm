import type { Metadata } from "next";
import Link from "next/link";
import { LegalLayout } from "@/components/legal/LegalLayout";

export const metadata: Metadata = { title: "Data Deletion" };

export default function DataDeletionPage() {
  return (
    <LegalLayout
      title="Data Deletion"
      subtitle="How to delete data held by this OpenDM instance."
    >
      <section>
        <h2>Through Meta</h2>
        <p>
          If you connected your Instagram or Facebook account to this instance, you can
          request deletion from your Meta account settings (Apps and Websites → this
          app → Remove, then request data deletion). Meta sends the request to this
          instance automatically and gives you a confirmation code.
        </p>
        <p>
          Check the status of a request on the{" "}
          <Link href="/data-deletion/status" className="underline underline-offset-4">
            status page
          </Link>{" "}
          with your confirmation code.
        </p>
      </section>
      <section>
        <h2>Manually</h2>
        <p>
          Signed-in users can disconnect connected accounts in Settings, which deletes
          stored access tokens. To delete your console account and all associated data,
          contact the instance operator at [operator email].
        </p>
      </section>
      <section>
        <h2>What gets deleted</h2>
        <p>
          Connected-account tokens, automations, contacts created by automations, and
          delivery logs tied to the account. Deletion is permanent.
        </p>
      </section>
    </LegalLayout>
  );
}
