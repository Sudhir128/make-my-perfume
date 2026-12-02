export function verifyRazorpayCheckoutSignature(
  razorpayOrderId: string,
  razorpayPaymentId: string,
  signature: string,
  keySecret: string,
): boolean;

export function verifyRazorpayCheckoutPayload(
  body: Record<string, unknown>,
  env?: Record<string, string | undefined>,
  fetchImpl?: typeof fetch,
  authHeader?: string,
): Promise<{ statusCode: number; payload: Record<string, unknown> }>;

export default function handler(req: any, res: any): Promise<void>;
