import { usePage } from '@inertiajs/react';

import AppLayout, { type Shared } from '../layouts/AppLayout';

export default function Dashboard() {
    const { auth } = usePage<Shared>().props;

    return (
        <AppLayout title="Dashboard">
            <h1 className="text-xl font-medium">Dashboard</h1>
            <p className="mt-2 text-sm text-[#706f6c] dark:text-[#A1A09A]">You're logged in, {auth.user?.name}.</p>
        </AppLayout>
    );
}
