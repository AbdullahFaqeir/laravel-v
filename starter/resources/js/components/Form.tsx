import type { ButtonHTMLAttributes, InputHTMLAttributes, ReactNode } from 'react';

/** A labelled input with the error the server gave it. */
export function Field({
    label,
    error,
    aside,
    ...input
}: InputHTMLAttributes<HTMLInputElement> & { label: string; error?: string; aside?: ReactNode }) {
    return (
        <div className="grid gap-1.5">
            <div className="flex items-center justify-between">
                <label htmlFor={input.id} className="text-sm font-medium">
                    {label}
                </label>
                {aside}
            </div>
            <input
                {...input}
                className="rounded-md border border-[#19140035] bg-white px-3 py-2 text-sm shadow-xs outline-none focus:border-[#1b1b18] aria-invalid:border-red-500 dark:border-[#3E3E3A] dark:bg-[#161615] dark:focus:border-[#EDEDEC]"
                aria-invalid={error ? true : undefined}
            />
            {error && <p className="text-sm text-red-600">{error}</p>}
        </div>
    );
}

/** The form's main button, which waits while the request runs. */
export function Submit({ children, ...button }: ButtonHTMLAttributes<HTMLButtonElement>) {
    return (
        <button
            type="submit"
            {...button}
            className="mt-2 w-full rounded-md bg-[#1b1b18] px-4 py-2 text-sm font-medium text-white transition hover:bg-black disabled:opacity-50 dark:bg-[#EDEDEC] dark:text-[#1b1b18] dark:hover:bg-white"
        >
            {children}
        </button>
    );
}

/** A status the previous request flashed, such as a sent link. */
export function Status({ message }: { message?: string | null }) {
    if (!message) return null;

    return <div className="mb-4 text-center text-sm font-medium text-green-600">{message}</div>;
}

export const textLink =
    'text-[#1b1b18] underline decoration-[#1b1b18]/30 underline-offset-4 hover:decoration-[#1b1b18] dark:text-[#EDEDEC] dark:decoration-[#EDEDEC]/30 dark:hover:decoration-[#EDEDEC]';
