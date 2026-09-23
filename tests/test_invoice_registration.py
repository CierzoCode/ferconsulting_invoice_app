import unittest
from unittest.mock import Mock, patch
from uuid import uuid4

from starlette.requests import Request

import main


class InvoiceRegistrationTests(unittest.TestCase):
    def test_retry_returns_same_invoice_without_repeating_side_effects(self):
        request_id = uuid4()
        payload = main.InvoiceIn(
            request_id=request_id,
            invoice_type="invoice",
            fiscal_year=2026,
            invoice_date="2026-09-23",
            client={"name": "Cliente de prueba", "email": "test@example.com"},
            items=[{"description": "Servicio", "quantity": 1, "unit_price": 10}],
        )
        request = Request({"type": "http", "method": "POST", "path": "/api/invoices", "headers": []})
        saved = {"id": str(request_id), "invoice_number": "FAC-2026.283", "sequence": 283}
        store = Mock()
        store.create_fer_invoice_atomic.side_effect = [
            {"invoice": saved, "created": True},
            {"invoice": saved, "created": False},
        ]

        with (
            patch.object(main, "active_store", return_value=store),
            patch.object(main, "next_invoice_preview", side_effect=RuntimeError("preview failed")),
            patch.object(main, "update_client_price_history") as prices,
            patch.object(main, "audit_log") as audit,
            patch.object(main, "storage_name", return_value="supabase"),
        ):
            first = main.create_invoice(payload, request, {"id": 1, "username": "test"})
            second = main.create_invoice(payload, request, {"id": 1, "username": "test"})

        self.assertEqual(first["invoice"], saved)
        self.assertEqual(second["invoice"], saved)
        self.assertIsNone(first["next"])
        self.assertEqual(store.create_fer_invoice_atomic.call_count, 2)
        self.assertEqual([call.args[0]["id"] for call in store.create_fer_invoice_atomic.call_args_list], [str(request_id)] * 2)
        store.reserve_invoice_number.assert_not_called()
        store.update_client_defaults.assert_called_once()
        prices.assert_called_once()
        audit.assert_called_once()


if __name__ == "__main__":
    unittest.main()
