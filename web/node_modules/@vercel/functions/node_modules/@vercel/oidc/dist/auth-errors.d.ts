/**
 * Error thrown when no authentication configuration is found.
 * This typically means the user needs to log in.
 */
export declare class AccessTokenMissingError extends Error {
    name: string;
    constructor();
}
/**
 * Error thrown when attempting to refresh the authentication token fails.
 * This includes cases where no refresh token is available.
 */
export declare class RefreshAccessTokenFailedError extends Error {
    name: string;
    constructor(cause?: unknown);
}
/**
 * Error thrown when the Vercel token endpoint does not return a Vercel App
 * token, or when the workload's OIDC token is empty.
 */
export declare class VercelAppTokenError extends Error {
    name: string;
    /**
     * The error code from the token endpoint: the OAuth `error` code, for example
     * `invalid_client`, or `rate_limited` after too many requests.
     */
    readonly code?: string;
    /** The HTTP status of the token endpoint response. */
    readonly status?: number;
    /** The `Retry-After` time of the token endpoint response, in milliseconds. */
    readonly retryAfterMs?: number;
    constructor(message: string, options?: {
        code?: string;
        status?: number;
        retryAfterMs?: number;
    });
}
