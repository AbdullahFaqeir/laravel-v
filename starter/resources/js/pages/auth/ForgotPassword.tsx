import { Link, useForm } from '@inertiajs/react';
import type { FormEvent } from 'react';

import { Field, Status, Submit, textLink } from '../../components/Form';
import AuthLayout from '../../layouts/AuthLayout';

interface Props {
    status?: string | null;
}

export default function ForgotPassword({ status }: Props) {
    const form = useForm({ email: '' });

    function submit(event: FormEvent) {
        event.preventDefault();
        form.post('/forgot-password');
    }

    return (
        <AuthLayout title="Forgot password" description="Enter your email to receive a password reset link">
            <Status message={status} />
            <form onSubmit={submit} className="grid gap-5">
                <Field
                    id="email"
                    type="email"
                    label="Email address"
                    required
                    autoFocus
                    autoComplete="off"
                    placeholder="email@example.com"
                    value={form.data.email}
                    onChange={(e) => form.setData('email', e.target.value)}
                    error={form.errors.email}
                />
                <Submit disabled={form.processing}>Email password reset link</Submit>
            </form>
            <p className="mt-6 text-center text-sm text-[#706f6c]">
                Or, return to{' '}
                <Link href="/login" className={textLink}>
                    log in
                </Link>
            </p>
        </AuthLayout>
    );
}
