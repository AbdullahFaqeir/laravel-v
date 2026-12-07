import { Link, usePage } from '@inertiajs/react';
import type { ReactNode } from 'react';

import AppLayout from './AppLayout';

const pages = [
    { title: 'Profile', href: '/settings/profile' },
    { title: 'Password', href: '/settings/password' },
    { title: 'Appearance', href: '/settings/appearance' },
];

/** A settings page: the settings menu beside the page's sections. */
export default function SettingsLayout({ title, children }: { title: string; children: ReactNode }) {
    const { url } = usePage();

    return (
        <AppLayout title={title}>
            <h1 className="text-xl font-medium">Settings</h1>
            <p className="mt-1 text-sm text-[#706f6c] dark:text-[#A1A09A]">Manage your profile and account settings</p>
            <div className="mt-8 flex flex-col gap-10 md:flex-row">
                <nav className="flex w-full shrink-0 flex-col gap-1 md:w-48">
                    {pages.map((page) => (
                        <Link
                            key={page.href}
                            href={page.href}
                            className={`rounded-md px-3 py-2 text-sm ${
                                url.startsWith(page.href)
                                    ? 'bg-[#19140010] font-medium dark:bg-[#ffffff15]'
                                    : 'hover:bg-[#19140008] dark:hover:bg-[#ffffff0d]'
                            }`}
                        >
                            {page.title}
                        </Link>
                    ))}
                </nav>
                <div className="grid max-w-xl flex-1 gap-12">{children}</div>
            </div>
        </AppLayout>
    );
}

/** A section of a settings page, under its heading. */
export function Section({ title, description, children }: { title: string; description: string; children: ReactNode }) {
    return (
        <section className="grid gap-6">
            <header>
                <h2 className="text-base font-medium">{title}</h2>
                <p className="mt-1 text-sm text-[#706f6c] dark:text-[#A1A09A]">{description}</p>
            </header>
            {children}
        </section>
    );
}
