#!/usr/bin/env python3
"""Generates docs/er/ER.dot (Chen notation) for S4 Event Ticketing.

Render:  python3 docs/er/make_er.py && dot -Tpdf docs/er/ER.dot -o docs/ER.pdf

Notation
  rectangle                entity type          (double border = weak entity)
  diamond                  relationship type    (double border = identifying relationship)
  underlined attribute     key attribute        (PK)
  ~underlined~ italic      partial key of a weak entity
  attr*                    confidential attribute (BR12)
  {attr}                   derived / maintained balance attribute
  double line              total participation  (single line = partial)
  1 / N / M on a line      cardinality ratio
  circle "d" + ISA         disjoint specialization (double line from supertype = total)
"""
from pathlib import Path

ENTITIES = {
    # name: (weak?, [(attr, kind)])   kind: pk | pkey (partial key) | '' | conf | derived
    "ORGANIZER": (False, [("organizer_id", "pk"), ("name", ""), ("kind", ""), ("email", ""),
                          ("phone", ""), ("commission_rate", "conf"), ("contract_fee", "conf"),
                          ("contract_start", ""), ("contract_end", "")]),
    "VENUE": (False, [("venue_id", "pk"), ("name", ""), ("city", ""), ("address", ""),
                      ("is_partner", "")]),
    "HALL": (False, [("hall_id", "pk"), ("name", "")]),
    "SECTION": (False, [("section_id", "pk"), ("name", "")]),
    "TICKET_CATEGORY": (False, [("category_id", "pk"), ("code", ""), ("name", "")]),
    "SEAT": (True, [("row_label", "pkey"), ("seat_no", "pkey")]),
    "EVENT": (False, [("event_id", "pk"), ("title", ""), ("kind", ""), ("duration_min", "")]),
    "CONCERT": (False, [("artist", ""), ("genre", "")]),
    "THEATRE_PLAY": (False, [("playwright", ""), ("director", ""), ("age_limit", "")]),
    "FILM_SCREENING": (False, [("film_title", ""), ("language", ""), ("is_subtitled", "")]),
    "PERFORMANCE": (False, [("performance_id", "pk"), ("starts_at", ""), ("ends_at", ""),
                            ("seats_remaining", "derived")]),
    "CUSTOMER": (False, [("customer_id", "pk"), ("full_name", ""), ("email", ""),
                         ("phone", ""), ("city", ""), ("created_at", "")]),
    "BOOKING": (False, [("booking_id", "pk"), ("channel", ""), ("status", ""), ("held_at", ""),
                        ("confirmed_at", ""), ("subtotal", "derived"), ("discount", "derived"),
                        ("service_fee", "derived"), ("vat", "derived"), ("total", "derived")]),
    "BOOKING_LINE": (True, [("line_no", "pkey"), ("unit_price", "")]),
    "PROMO_CODE": (False, [("promo_code_id", "pk"), ("code", ""), ("discount_pct", ""),
                           ("valid_from", ""), ("valid_to", ""), ("max_redemptions", "")]),
    "PAYMENT": (False, [("payment_id", "pk"), ("method", ""), ("amount", ""), ("paid_at", "")]),
    "REFUND": (False, [("refund_id", "pk"), ("amount", ""), ("refunded_at", ""), ("reason", "")]),
    "STAFF": (False, [("staff_id", "pk"), ("full_name", ""), ("email", ""), ("job", ""),
                      ("hired_at", "")]),
    "SEAT_STATUS_HISTORY": (False, [("history_id", "pk"), ("action", ""), ("old_status", ""),
                                    ("new_status", ""), ("changed_at", ""), ("changed_by", "")]),
    "AUDIT_LOG": (False, [("audit_id", "pk"), ("table_name", ""), ("row_key", ""),
                          ("operation", ""), ("old_value", ""), ("new_value", ""),
                          ("changed_by", ""), ("changed_at", "")]),
}

# (id, label, identifying?, attributes, (entityA, cardA, totalA), (entityB, cardB, totalB))
RELS = [
    ("r_organizes", "ORGANIZES", False, [], ("ORGANIZER", "1", False), ("EVENT", "N", True)),
    ("r_hashall", "HAS_HALL", False, [], ("VENUE", "1", True), ("HALL", "N", True)),
    ("r_hassection", "HAS_SECTION", False, [], ("HALL", "1", True), ("SECTION", "N", True)),
    ("r_hasseat", "HAS_SEAT", True, [], ("SECTION", "1", True), ("SEAT", "N", True)),
    ("r_incat", "IN_CATEGORY", False, [], ("TICKET_CATEGORY", "1", False), ("SECTION", "N", True)),
    ("r_ofevent", "OF_EVENT", False, [], ("EVENT", "1", False), ("PERFORMANCE", "N", True)),
    ("r_heldin", "HELD_IN", False, [], ("HALL", "1", False), ("PERFORMANCE", "N", True)),
    ("r_price", "PRICE_LIST", False, ["price"], ("PERFORMANCE", "M", True),
     ("TICKET_CATEGORY", "N", False)),
    ("r_seatstatus", "SEAT_STATUS", False, ["status", "booking_ref", "updated_at"],
     ("PERFORMANCE", "M", True), ("SEAT", "N", False)),
    ("r_histperf", "HISTORY_OF", False, [], ("PERFORMANCE", "1", True),
     ("SEAT_STATUS_HISTORY", "N", True)),
    ("r_histseat", "CHANGE_OF", False, [], ("SEAT", "1", False),
     ("SEAT_STATUS_HISTORY", "N", True)),
    ("r_histbooking", "CAUSED_BY", False, [], ("BOOKING", "1", False),
     ("SEAT_STATUS_HISTORY", "N", False)),
    ("r_places", "PLACES", False, [], ("CUSTOMER", "1", False), ("BOOKING", "N", True)),
    ("r_bookedfor", "BOOKED_FOR", False, [], ("PERFORMANCE", "1", False), ("BOOKING", "N", True)),
    ("r_soldby", "SOLD_BY", False, [], ("STAFF", "1", False), ("BOOKING", "N", False)),
    ("r_hasline", "HAS_LINE", True, [], ("BOOKING", "1", False), ("BOOKING_LINE", "N", True)),
    ("r_ticketfor", "TICKET_FOR", False, [], ("SEAT", "1", False), ("BOOKING_LINE", "N", True)),
    ("r_redeems", "REDEEMS", False, ["redeemed_at"], ("PROMO_CODE", "1", False),
     ("BOOKING", "N", False)),
    ("r_paidby", "PAID_BY", False, [], ("BOOKING", "1", False), ("PAYMENT", "N", True)),
    ("r_refunded", "REFUNDED_BY", False, [], ("BOOKING", "1", False), ("REFUND", "N", True)),
    ("r_checkin", "CHECKS_IN", False, ["gate", "checked_in_at"], ("STAFF", "1", False),
     ("BOOKING_LINE", "N", False)),
    ("r_worksat", "WORKS_AT", False, [], ("VENUE", "1", False), ("STAFF", "N", False)),
    ("r_usher", "USHER_ASSIGNMENT", False, ["section"], ("STAFF", "M", False),
     ("PERFORMANCE", "N", False)),
]


def esc(s):
    return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


def attr_html(a, kind):
    if kind == "pk":
        return f"<U>{esc(a)}</U>"
    if kind == "pkey":
        return f"<I><U>{esc(a)}</U></I> <FONT POINT-SIZE='8'>(partial key)</FONT>"
    if kind == "conf":
        return f"{esc(a)}*"
    if kind == "derived":
        return "{" + esc(a) + "}"
    return esc(a)


def entity_node(name, weak, attrs):
    rows = "".join(f"<TR><TD ALIGN='LEFT'>{attr_html(a, k)}</TD></TR>" for a, k in attrs)
    inner = (f"<TABLE BORDER='1' CELLBORDER='0' CELLSPACING='0' CELLPADDING='3' BGCOLOR='white'>"
             f"<TR><TD BGCOLOR='#dde6f5'><B>{name}</B></TD></TR>{rows}</TABLE>")
    if weak:
        inner = (f"<TABLE BORDER='1' CELLBORDER='0' CELLSPACING='2' CELLPADDING='0'>"
                 f"<TR><TD>{inner}</TD></TR></TABLE>")
    return f'  {name} [shape=plain label=<{inner}>];'


def edge(a, b, card, total):
    color = '"black:invis:black"' if total else "black"
    return f'  {a} -- {b} [label="{card}" color={color} penwidth=1.1];'


def main():
    out = [
        "graph ER {",
        '  graph [layout=dot rankdir=LR overlap=false splines=true nodesep=0.35 ranksep=0.55 '
        'fontname="Helvetica" label="S4 Event Ticketing (Ladin Tickets) — ER diagram v1 (Chen notation)" ' 'labelloc=t fontsize=16];',
        '  node [fontname="Helvetica" fontsize=10];',
        '  edge [fontname="Helvetica" fontsize=10 fontcolor="#b00020"];',
    ]
    for name, (weak, attrs) in ENTITIES.items():
        out.append(entity_node(name, weak, attrs))
    for rid, label, ident, attrs, (ea, ca, ta), (eb, cb, tb) in RELS:
        per = 2 if ident else 1
        out.append(f'  {rid} [shape=diamond label="{label}" peripheries={per} style=filled '
                   f'fillcolor="#fff3d6" fontsize=9 margin="0.02,0.02"];')
        for at in attrs:
            aid = f"{rid}_{at}"
            out.append(f'  {aid} [shape=ellipse label="{at}" fontsize=9 height=0.3];')
            out.append(f"  {rid} -- {aid};")
        out.append(edge(ea, rid, ca, ta))
        out.append(edge(rid, eb, cb, tb))
    # recursive relationship STAFF supervises STAFF
    out += [
        '  r_supervises [shape=diamond label="SUPERVISES" style=filled fillcolor="#fff3d6" '
        'fontsize=9 margin="0.02,0.02"];',
        '  STAFF -- r_supervises [label="1  supervisor" color=black];',
        '  STAFF -- r_supervises [label="N  subordinate" color=black];',
    ]
    # specialization
    out += [
        '  isa_event [shape=circle label="d" width=0.35 fixedsize=true];',
        '  EVENT -- isa_event [color="black:invis:black" label="ISA (total, disjoint) on kind"];',
        "  isa_event -- CONCERT;",
        "  isa_event -- THEATRE_PLAY;",
        "  isa_event -- FILM_SCREENING;",
        '  note_audit [shape=note fontsize=9 label="AUDIT_LOG has no ER relationship: it logs\\n'
        'changes of PRICE_LIST and ORGANIZER contract\\nterms generically (row_key, old/new as jsonb)."];',
        "  AUDIT_LOG -- note_audit [style=dotted];",
        '  note_line [shape=note fontsize=9 label="BOOKING–HAS_LINE is partial in the database\\n'
        '(a booking exists before hold_seats adds lines);\\nBR2: a CONFIRMED booking has >= 1 line."];',
        "  BOOKING -- note_line [style=dotted];",
        '  legend [shape=note fontsize=9 label="Legend\\l'
        'rectangle = entity type; double rectangle = weak entity\\l'
        'diamond = relationship; double diamond = identifying relationship\\l'
        'double line = total participation; single line = partial\\l'
        '1 / N / M = cardinality ratio\\l'
        'underlined = key; italic underlined = partial key\\l'
        'attr* = confidential (BR12); {attr} = maintained / derived value\\l'
        'circle d = disjoint specialization\\l"];',
        "  legend -- AUDIT_LOG [style=invis];",
        "}",
    ]
    Path(__file__).with_name("ER.dot").write_text("\n".join(out) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
