import { Link, useForm, usePage } from '@inertiajs/react';
import { useState, type FormEvent } from 'react';

import { Field, Status, Submit, textLink } from '../../components/Form';
import type { Shared } from '../../layouts/AppLayout';
import SettingsLayout, { Section } from '../../layouts/SettingsLayout';

interface Props {
    mustVerifyEmail: boolean;
    verified: boolean;
}

export default function Profile({ mustVerifyEmail, verified }: Props) {
    const { auth, status } = usePage<Shared>().props;
    const form = useForm({ name: auth.user?.name ?? '', email: auth.user?.email ?? '' });

    function submit(event: FormEvent) {
        event.preventDefault();
        form.patch('/settings/profile', { preserveScroll: true });
    }

    return (
        <SettingsLayout title="Profile settings">
            <Section title="Profile information" description="Update your name and email address">
                <Status message={status} />
                <form onSubmit={submit} className="grid gap-5">
                    <Field
                        id="name"
                        label="Name"
                        required
                        autoComplete="name"
                        value={form.data.name}
                        onChange={(e) => form.setData('name', e.target.value)}
                        error={form.errors.name}
                    />
                    <Field
                        id="email"
                        type="email"
                        label="Email address"
                        required
                        autoComplete="username"
                        value={form.data.email}
                        onChange={(e) => form.setData('email', e.target.value)}
                        error={form.errors.email}
                    />
                    {mustVerifyEmail && !verified && (
                        <p className="text-sm text-[#706f6c] dark:text-[#A1A09A]">
                            Your email address is unverified.{' '}
                            <Link href="/email/verification-notification" method="post" as="button" className={textLink}>
                                Click here to resend the verification email.
                            </Link>
                        </p>
                    )}
                    <Submit disabled={form.processing}>Save</Submit>
                </form>
            </Section>
            <DeleteUser />
        </SettingsLayout>
    );
}

function DeleteUser() {
    const [confirming, setConfirming] = useState(false);
    const form = useForm({ password: '' });

    function submit(event: FormEvent) {
        event.preventDefault();
        form.delete('/settings/profile', {
            preserveScroll: true,
            onFinish: () => form.reset('password'),
        });
    }

    return (
        <Section title="Delete account" description="Delete your account and all of its resources">
            <div className="grid gap-4 rounded-lg border border-red-200 bg-red-50 p-4 text-sm text-red-700 dark:border-red-900 dark:bg-red-950/40 dark:text-red-200">
                <p className="font-medium">Warning</p>
                <p>Please proceed with caution, this cannot be undone.</p>
                {confirming ? (
                    <form onSubmit={submit} className="grid gap-4 text-[#1b1b18] dark:text-[#EDEDEC]">
                        <p>
                            Once your account is deleted, all of its resources and data will also be permanently deleted.
                            Please enter your password to confirm you would like to permanently delete your account.
                        </p>
                        <Field
                            id="password"
                            type="password"
                            label="Password"
                            autoFocus
                            autoComplete="current-password"
                            placeholder="Password"
                            value={form.data.password}
                            onChange={(e) => form.setData('password', e.target.value)}
                            error={form.errors.password}
                        />
                        <div className="flex gap-3">
                            <button
                                type="button"
                                onClick={() => setConfirming(false)}
                                className="rounded-md border border-[#19140035] px-4 py-2 dark:border-[#3E3E3A]"
                            >
                                Cancel
                            </button>
                            <button
                                type="submit"
                                disabled={form.processing}
                                className="rounded-md bg-red-600 px-4 py-2 font-medium text-white hover:bg-red-700 disabled:opacity-50"
                            >
                                Delete account
                            </button>
                        </div>
                    </form>
                ) : (
                    <button
                        type="button"
                        onClick={() => setConfirming(true)}
                        className="w-fit rounded-md bg-red-600 px-4 py-2 font-medium text-white hover:bg-red-700"
                    >
                        Delete account
                    </button>
                )}
            </div>
        </Section>
    );
}
