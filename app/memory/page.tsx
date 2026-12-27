import { MemoryPage } from "../../components/memory";
import { Shell } from "../../components/shell";
import { SetupMissing } from "../../components/setup-missing";
import { setupAvailable } from "../../lib/setup";
export default function Page() { return setupAvailable() ? <Shell><MemoryPage /></Shell> : <SetupMissing />; }
