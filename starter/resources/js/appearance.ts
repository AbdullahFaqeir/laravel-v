import { useCallback, useEffect, useState } from 'react';

export type Appearance = 'light' | 'dark' | 'system';

const query = () => window.matchMedia('(prefers-color-scheme: dark)');

/** Marks the page dark for dark, or for system when the device is dark. */
export function applyTheme(appearance: Appearance) {
    const dark = appearance === 'dark' || (appearance === 'system' && query().matches);
    document.documentElement.classList.toggle('dark', dark);
}

function stored(): Appearance {
    const value = localStorage.getItem('appearance');
    return value === 'light' || value === 'dark' ? value : 'system';
}

/** Applies the saved appearance, and follows the device while it's system. */
export function initializeTheme() {
    applyTheme(stored());
    query().addEventListener('change', () => applyTheme(stored()));
}

/**
 * The appearance the user picked, kept in localStorage for the page and in a
 * cookie for the server, which marks the next page dark before it draws.
 */
export function useAppearance() {
    const [appearance, setAppearance] = useState<Appearance>('system');

    const updateAppearance = useCallback((mode: Appearance) => {
        setAppearance(mode);
        localStorage.setItem('appearance', mode);
        document.cookie = `appearance=${mode};path=/;max-age=${365 * 24 * 60 * 60};SameSite=Lax`;
        applyTheme(mode);
    }, []);

    useEffect(() => setAppearance(stored()), []);

    return { appearance, updateAppearance } as const;
}
