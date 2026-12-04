export interface Env {
  DB: D1Database;

  // vars
  PUBLIC_URL: string;
  GOOGLE_PUBSUB_TOPIC: string;
  PUBSUB_SERVICE_ACCOUNT: string;
  /** Optional override; defaults to `${PUBLIC_URL}/pubsub`. */
  PUBSUB_AUDIENCE?: string;
  APNS_ENV: string;
  APNS_TOPIC: string;
  APNS_TEAM_ID: string;

  // secrets
  TOKEN_KEY: string;
  GOOGLE_CLIENT_ID: string;
  GOOGLE_CLIENT_SECRET: string;
  APNS_KEY_P8: string;
  APNS_KEY_ID: string;
}

export const GMAIL_SCOPE = "https://www.googleapis.com/auth/gmail.metadata";
/** The custom URL scheme the iPhone app listens on for the end of the connect flow. */
export const APP_CALLBACK = "mailroom://connected";
