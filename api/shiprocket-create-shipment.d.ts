export function createShiprocketShipmentPayload(
  body: Record<string, unknown>,
  env?: Record<string, string | undefined>,
  fetchImpl?: unknown,
  authHeader?: string,
): Promise<{ statusCode: number; payload: Record<string, unknown> }>;

export default function handler(req: any, res: any): Promise<void>;
