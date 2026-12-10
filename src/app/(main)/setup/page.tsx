import SetupWizard from "@/components/setup/SetupWizard";

/**
 * Setup Wizard. On a self-hosted instance this configures YOUR Meta
 * app. Any signed-in user may open it during first setup; once setup
 * is complete the API only lets the instance owner (OWNER_USER_ID /
 * OWNER_EMAIL) change it, and redacts the live verify token for
 * everyone else. Middleware already requires sign-in for /setup.
 */
export default function SetupPage() {
  return <SetupWizard />;
}
