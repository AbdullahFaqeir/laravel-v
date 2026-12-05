import { Link, useForm } from '@inertiajs/react';
import type { FormEvent } from 'react';

import { Submit, textLink } from '../../components/Form';
import AuthLayout from '../../layouts/AuthLayout';

interface Props {
    status?: string | null;
}

export default function VerifyEmail({ status }: Props) {
    const form = useForm({});

    function submit(event: FormEvent) {
        event.preventDefault();
        form.post('/email/verification-notification');
    }

    return (
        <AuthLayout
            title="Verify email"
            description="Please verify your email address by clicking on the link we just emailed to you."
        >
            {status === 'verification-link-sent' && (
                <div className="mb-4 text-center text-sm font-medium text-green-600">
                    A new verification link has been sent to the email address you provided during registration.
                </div>
            )}
            <form onSubmit={submit} className="grid gap-5 text-center">
                <Submit disabled={form.processing}>Resend verification email</Submit>
                <Link href="/logout" method="post" as="button" className={`mx-auto text-sm ${textLink}`}>
                    Log out
                </Link>
            </form>
        </AuthLayout>
    );
}
