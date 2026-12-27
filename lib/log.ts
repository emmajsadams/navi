/** What may go in a log about a failure: its kind and Convex's request id. Messages can quote what was being saved, so they never go in. */
export function describeFailure(cause: unknown) {
  if (!(cause instanceof Error)) return "Unknown error";
  const request = /\[Request ID: ([0-9a-f]+)\]/i.exec(cause.message)?.[1];
  return cause.name + (request ? ` (request ${request})` : "");
}
