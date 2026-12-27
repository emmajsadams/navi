import { SetupMissing } from "../../components/setup-missing";
import { SignIn } from "../../components/sign-in";
import { setupAvailable } from "../../lib/setup";
import { signInSettings } from "../../lib/sign-in";
export default async function Page({ searchParams }: { searchParams: Promise<{ problem?: string | string[] }> }) {
  return setupAvailable() ? <SignIn account={signInSettings() !== null} problem={String((await searchParams).problem ?? "")} /> : <SetupMissing />;
}
