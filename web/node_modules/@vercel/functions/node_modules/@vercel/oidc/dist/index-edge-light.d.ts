import { ExchangeVercelOidcTokenOptions } from './exchange-vercel-oidc-token';
export { getContext } from './get-context';
export { AccessTokenMissingError, RefreshAccessTokenFailedError, VercelAppTokenError, } from './auth-errors';
export { createVercelAppAuthHeaders, createVercelAppTokenProvider, type VercelAppTokenProviderOptions, } from './create-vercel-app-token-provider';
export { getVercelOidcTokenSync } from './get-vercel-oidc-token-sync';
export { exchangeVercelOidcToken, type ExchangeVercelOidcTokenOptions, } from './exchange-vercel-oidc-token';
/**
 * Gets the current OIDC token in Edge Runtime.
 *
 * Edge Runtime does not support automatic token refresh, so this returns the
 * request-scoped token without checking expiration.
 */
export declare function getVercelOidcToken(options?: ExchangeVercelOidcTokenOptions): Promise<string>;
export declare function getVercelToken(): Promise<string>;
/**
 * Fails only when the token is read, so a provider created at module scope
 * does not break a bundle that is shared with Edge Runtime.
 */
export declare function oidcTokenFromFile(_filePath: string): () => Promise<string>;
