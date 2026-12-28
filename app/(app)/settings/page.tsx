import { SettingsPage } from "../../../components/settings";
import { signInSettings } from "../../../lib/sign-in";
export default function Page() { return <SettingsPage account={signInSettings() !== null} />; }
