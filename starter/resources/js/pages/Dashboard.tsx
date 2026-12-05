import { Head, Link, usePage } from '@inertiajs/react';

import laravel from '../../images/laravel.svg';
import { textLink } from '../components/Form';

interface Shared {
    name: string;
    auth: { user: { name: string; email: string } | null };
    [key: string]: unknown;
}

export default function Dashboard() {
    const { name, auth } = usePage<Shared>().props;

    return (
        <>
            <Head title="Dashboard" />
            <div className="min-h-screen bg-[#FDFDFC] text-[#1b1b18]">
                <header className="flex items-center justify-between border-b border-[#19140035] px-6 py-4">
                    <Link href="/" className="flex items-center gap-3">
                        <img src={laravel} alt="Laravel" className="h-6 w-auto" />
                        <span className="text-sm font-medium">{name}</span>
                    </Link>
                    <div className="flex items-center gap-4 text-sm">
                        <span className="text-[#706f6c]">{auth.user?.email}</span>
                        <Link href="/logout" method="post" as="button" className={textLink}>
                            Log out
                        </Link>
                    </div>
                </header>
                <main className="mx-auto max-w-5xl px-6 py-10">
                    <h1 className="text-xl font-medium">Dashboard</h1>
                    <p className="mt-2 text-sm text-[#706f6c]">You're logged in, {auth.user?.name}.</p>
                </main>
            </div>
        </>
    );
}
