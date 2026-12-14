import unittest
from unittest.mock import Mock, patch
from uuid import uuid4

from starlette.requests import Request

import main


class InvoiceRegistrationTests(unittest.TestCase):
    def test_stale_number_returns_current_preview_without_side_effects(self):
        payload = main.InvoiceIn(
            request_id=uuid4(),
            expected_invoice_number="FAC-2026.405",
            fiscal_year=2026,
            client={"name": "Cliente de prueba", "email": "test@example.com"},
            items=[{"description": "Servicio", "quantity": 1, "unit_price": 10}],
        )
        store = Mock()
        preview = {"invoice_number": "FAC-2026.406", "sequence": 406}
        store.create_fer_invoice_atomic.return_value = {"conflict": preview}
        with (
            patch.object(main, "active_store", return_value=store),
            patch.object(main, "audit_log") as audit,
            self.assertRaises(main.HTTPException) as error,
        ):
            main.create_invoice(payload, Mock(), {"id": 1})
        self.assertEqual(error.exception.status_code, 409)
        self.assertEqual(error.exception.detail["next"], preview)
        store.update_client_defaults.assert_not_called()
        audit.assert_not_called()

    def test_counter_rejects_used_numbers_and_gaps(self):
        store = Mock()
        store.preview_invoice_number.return_value = {"sequence": 406}
        with patch.object(main, "active_store", return_value=store):
            for number in (405, 407):
                counter = main.InvoiceCounterIn(fiscal_year=2026, prefix="FAC-", next_sequence=number)
                with self.assertRaises(main.HTTPException) as error:
                    main.update_invoice_counter(counter, Mock(), {"id": 1})
                self.assertEqual(error.exception.status_code, 409)
        store.set_invoice_counter.assert_not_called()

    def test_retry_returns_same_invoice_without_repeating_side_effects(self):
        request_id = uuid4()
        payload = main.InvoiceIn(
            request_id=request_id,
            expected_invoice_number="FAC-2026.283",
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
        self.assertEqual(store.create_fer_invoice_atomic.call_args.args[0]["invoice_number"], "FAC-2026.283")
        self.assertEqual([call.args[0]["id"] for call in store.create_fer_invoice_atomic.call_args_list], [str(request_id)] * 2)
        store.reserve_invoice_number.assert_not_called()
        store.update_client_defaults.assert_called_once()
        prices.assert_called_once()
        audit.assert_called_once()


if __name__ == "__main__":
    unittest.main()
