// Google sign-in via Google Identity Services (OAuth 2.0 token popup) —
// replaces Firebase Auth. The access token is sent to POST /auth/google,
// where the server checks it with Google (audience = this client ID).
// The client ID is public; no client secret is used in this flow.

export const GOOGLE_CLIENT_ID =
  import.meta.env.VITE_GOOGLE_CLIENT_ID ||
  '295776629143-ivhmtl6mfn6c5c5naeu4hro33in13h61.apps.googleusercontent.com';

const GSI_SRC = 'https://accounts.google.com/gsi/client';

type TokenResponse = { access_token?: string; error?: string; error_description?: string };
type TokenClient = { requestAccessToken: (o?: { prompt?: string }) => void };
type GoogleOAuth2 = {
  initTokenClient: (cfg: {
    client_id: string;
    scope: string;
    callback: (r: TokenResponse) => void;
    error_callback?: (e: { type?: string; message?: string }) => void;
  }) => TokenClient;
};

declare global {
  interface Window {
    google?: { accounts?: { oauth2?: GoogleOAuth2 } };
  }
}

let scriptPromise: Promise<void> | null = null;

function loadGsi(): Promise<void> {
  if (window.google?.accounts?.oauth2) return Promise.resolve();
  if (!scriptPromise) {
    scriptPromise = new Promise((resolve, reject) => {
      const s = document.createElement('script');
      s.src = GSI_SRC;
      s.async = true;
      s.defer = true;
      s.onload = () => resolve();
      s.onerror = () => {
        scriptPromise = null;
        reject(new Error('Could not load Google sign-in'));
      };
      document.head.appendChild(s);
    });
  }
  return scriptPromise;
}

/** Opens the Google account popup and resolves with an OAuth access token.
 *  Rejects with `{ code: 'auth/popup-closed-by-user' }` when the user closes it. */
export async function getGoogleAccessToken(): Promise<string> {
  await loadGsi();
  const oauth2 = window.google?.accounts?.oauth2;
  if (!oauth2) throw new Error('Google sign-in is unavailable');

  return new Promise<string>((resolve, reject) => {
    const client = oauth2.initTokenClient({
      client_id: GOOGLE_CLIENT_ID,
      scope: 'openid email profile',
      callback: (r) => {
        if (r.access_token) resolve(r.access_token);
        else reject(new Error(r.error_description || r.error || 'Google sign-in failed'));
      },
      error_callback: (e) => {
        if (e?.type === 'popup_closed') {
          reject(Object.assign(new Error('Popup closed'), { code: 'auth/popup-closed-by-user' }));
        } else {
          reject(new Error(e?.message || 'Google sign-in failed'));
        }
      },
    });
    client.requestAccessToken({ prompt: 'select_account' });
  });
}
