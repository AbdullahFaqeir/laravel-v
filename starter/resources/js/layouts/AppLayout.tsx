import { Head, Link, usePage } from '@inertiajs/react';
import type { ReactNode } from 'react';

import laravel from '../../images/laravel.svg';
import { textLink } from '../components/Form';

export interface Shared {
    name: string;
    auth: { user: { name: string; email: string; email_verified_at: string | null } | null };
    status?: string | null;
    [key: string]: unknown;
}

/** A logged-in page: the header with the dashboard, settings and logout. */
export default function AppLayout({ title, children }: { title: string; children: ReactNode }) {
    const { name, auth } = usePage<Shared>().props;

    return (
        <>
            <Head title={title} />
            <div className="min-h-screen bg-[#FDFDFC] text-[#1b1b18] dark:bg-[#0a0a0a] dark:text-[#EDEDEC]">
                <header className="flex items-center justify-between border-b border-[#19140035] px-6 py-4 dark:border-[#3E3E3A]">
                    <div className="flex items-center gap-6">
                        <Link href="/" className="flex items-center gap-3">
                            <img src={laravel} alt="Laravel" className="h-6 w-auto" />
                            <span className="text-sm font-medium">{name}</span>
                        </Link>
                        <nav className="flex gap-4 text-sm">
                            <Link href="/dashboard" className={textLink}>
                                Dashboard
                            </Link>
                            <Link href="/settings/profile" className={textLink}>
                                Settings
                            </Link>
                        </nav>
                    </div>
                    <div className="flex items-center gap-4 text-sm">
                        <span className="text-[#706f6c] dark:text-[#A1A09A]">{auth.user?.email}</span>
                        <Link href="/logout" method="post" as="button" className={textLink}>
                            Log out
                        </Link>
                    </div>
                </header>
                <main className="mx-auto max-w-5xl px-6 py-10">{children}</main>
            </div>
        </>
    );
}
