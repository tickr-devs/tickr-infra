"""Tests of claude_review_billing: the choice of what pays for a review, and that only the chosen
credential stays in the environment."""

from __future__ import annotations

import unittest

from claude_review_billing import FEDERATION, TOKEN, select_billing


def environment(**extra: str) -> dict[str, str]:
    """Both credentials present, as placeholders, plus `extra`."""
    return {**dict.fromkeys(FEDERATION, "id"), TOKEN: "placeholder", "PR": "1", **extra}


class SelectBillingTest(unittest.TestCase):
    def test_api_removes_the_subscription_token(self) -> None:
        environ = environment(REVIEW_BILLING="api")
        self.assertEqual(select_billing(environ), "api")
        self.assertNotIn(TOKEN, environ)
        self.assertTrue(all(name in environ for name in FEDERATION))

    def test_unset_or_empty_is_api(self) -> None:
        self.assertEqual(select_billing(environment()), "api")
        self.assertEqual(select_billing(environment(REVIEW_BILLING="")), "api")

    def test_subscription_removes_the_federation_variables(self) -> None:
        environ = environment(REVIEW_BILLING="subscription")
        self.assertEqual(select_billing(environ), "subscription")
        self.assertEqual(environ[TOKEN], "placeholder")
        self.assertFalse(any(name in environ for name in FEDERATION))
        self.assertEqual(environ["PR"], "1")

    def test_subscription_without_its_token_is_refused(self) -> None:
        for token in ("", "  "):
            environ = environment(REVIEW_BILLING="subscription", **{TOKEN: token})
            with self.assertRaisesRegex(ValueError, TOKEN):
                select_billing(environ)
        environ = environment(REVIEW_BILLING="subscription")
        del environ[TOKEN]
        with self.assertRaisesRegex(ValueError, TOKEN):
            select_billing(environ)

    def test_another_value_is_refused_without_naming_the_token(self) -> None:
        for value in ("max", "API", "Subscription", "subscription ", "subscription\n", " "):
            with self.assertRaises(ValueError) as caught:
                select_billing(environment(REVIEW_BILLING=value))
            self.assertIn(repr(value), str(caught.exception))
            self.assertNotIn("placeholder", str(caught.exception))


if __name__ == "__main__":
    unittest.main()
