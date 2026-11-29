export function retryPendingOutbox(
  authHeader: string | undefined,
  env?: Record<string, string | undefined>,
  fetchImpl?: typeof fetch,
): Promise<{ statusCode: number; payload: Record<string, unknown> }>;

export default function handler(req: any, res: any): Promise<void>;
