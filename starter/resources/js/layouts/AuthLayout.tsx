import { Head, Link } from '@inertiajs/react';
import type { ReactNode } from 'react';

import laravel from '../../images/laravel.svg';

interface Props {
    title: string;
    description: string;
    children: ReactNode;
}

/** Centres a guest page's card under the logo, as the Laravel starter kits do. */
export default function AuthLayout({ title, description, children }: Props) {
    return (
        <>
            <Head title={title} />
            <div className="flex min-h-screen flex-col items-center justify-center bg-[#FDFDFC] px-6 py-10 text-[#1b1b18] dark:bg-[#0a0a0a] dark:text-[#EDEDEC]">
                <div className="w-full max-w-sm">
                    <Link href="/" className="mb-8 flex justify-center">
                        <img src={laravel} alt="Laravel" className="h-8 w-auto" />
                    </Link>
                    <div className="mb-6 text-center">
                        <h1 className="text-xl font-medium">{title}</h1>
                        <p className="mt-1 text-sm text-[#706f6c] dark:text-[#A1A09A]">{description}</p>
                    </div>
                    {children}
                </div>
            </div>
        </>
    );
}
