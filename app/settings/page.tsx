import { Suspense } from "react";
import { SettingsPage } from "../../components/settings";
import { Shell } from "../../components/shell";
import { SetupMissing } from "../../components/setup-missing";
import { setupAvailable } from "../../lib/setup";
import { signInSettings } from "../../lib/sign-in";
export default function Page() { return setupAvailable() ? <Shell><Suspense><SettingsPage account={signInSettings() !== null} /></Suspense></Shell> : <SetupMissing />; }
