export { getContext } from './get-context';
export { AccessTokenMissingError, RefreshAccessTokenFailedError, VercelAppTokenError, } from './auth-errors';
export { exchangeVercelOidcToken, type ExchangeVercelOidcTokenOptions, } from './exchange-vercel-oidc-token';
export { createVercelAppAuthHeaders, createVercelAppTokenProvider, type VercelAppTokenProviderOptions, } from './create-vercel-app-token-provider';
export declare function getVercelOidcToken(): Promise<string>;
export declare function getVercelOidcTokenSync(): string;
export declare function getVercelToken(): Promise<string>;
/**
 * Fails only when the token is read, so a provider created at module scope
 * does not break a bundle that is shared with the browser.
 */
export declare function oidcTokenFromFile(_filePath: string): () => Promise<string>;
