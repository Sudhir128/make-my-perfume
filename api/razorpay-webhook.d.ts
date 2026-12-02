export function verifyRazorpayWebhookSignature(
  rawBody: string | Uint8Array,
  signatureHeader: string | undefined,
  secret: string | undefined,
): boolean;

export function processRazorpayWebhook(
  rawBody: string | Uint8Array,
  signatureHeader: string | undefined,
  env?: Record<string, string | undefined>,
  fetchImpl?: typeof fetch,
): Promise<{ statusCode: number; payload: Record<string, unknown> }>;

export default function handler(req: any, res: any): Promise<void>;
