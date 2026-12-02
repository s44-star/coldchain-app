# Priority 4 — Energy/water consumption and inventory (design, not built)

Status: **not built.** Both need decisions and, for consumption, hardware we have not tested.
This is the plan so it can be built in one or two focused stages when a customer asks for it.

## 1. Electricity and water consumption

### What a customer gets
- Per warehouse (and optionally per cold room): kWh and m³ per day, week and month; cost at their
  tariff; kWh per tonne stored or per m² as an efficiency figure; alerts for unusual use
  (for example a compressor running 40% more than its 4-week average, or water flowing at night).

### Data sources, in order of effort
1. **Manual meter readings** (no hardware): staff enter the meter value from a phone, with a photo.
   Consumption = difference between readings. Works on day one; accuracy depends on discipline.
2. **Smart energy meters over Modbus** (e.g. Schneider, Selec, L&T multifunction meters, RS-485):
   read through the Modbus gateway in `docs/hardware/INTEGRATIONS.md`. Real-time kW, kWh, power
   factor, voltage per phase. Hardware: meter ₹4,000–15,000 each + gateway. **Untested.**
3. **Pulse output meters** (water meters, older energy meters): ESP32 counts pulses and sends totals
   through the existing ingestion API as a new reading field. **Untested.**

### Data model (additive)
- `meters` (company, warehouse, optional zone/equipment, kind electricity|water, unit, multiplier,
  tariff per unit, source manual|device, device sensor link).
- `meter_readings` (meter, recorded_at, cumulative value, source, photo path) — cumulative values,
  so a missed reading never loses consumption; rollover and meter replacement handled explicitly.
- Daily rollup view per meter; alert types `consumption_high`, `water_flow_night`.
- No machine control. Readings only.

### Cost
Software: none beyond current hosting. Hardware per site: about ₹10,000–40,000 depending on meters.

## 2. Inventory (stock in cold storage)

### Why it is separate
Cold storages in India mostly bill by **space and time** (bags/crates/pallets × days), and many
already use paper registers or Tally. Inventory is a different product area (receipts, dispatch,
billing to farmers/traders) and should be designed with 2–3 real customers before building.

### Minimum useful scope
- Lots: owner (farmer/trader/company), commodity, quantity and unit (bags, crates, kg, pallets),
  received date, zone/chamber/rack, expected release, notes, photo of the receipt.
- Movements: receipt, transfer between zones, partial or full dispatch — insert-only, audited.
- Link to monitoring: each lot shows the temperature history of the zones it sat in, so a
  customer can be given a **storage certificate** for their lot. This is the feature competitors
  without sensors cannot offer.
- Reports: stock by owner/commodity/zone, ageing, movements.
- Later, if customers want it: storage rent invoices per lot (needs GST on our side first).

### Data model (additive)
- `inventory_parties`, `inventory_lots`, `inventory_movements` (insert-only), all company-scoped
  with RLS like the rest; zone link uses the existing composite keys.

## Decision needed from Subham
1. Which comes first — consumption (needs a site with meters) or inventory (needs 2–3 storage
   owners to confirm their register format)?
2. For inventory: do they bill per bag per month, per kg, or per chamber? This shapes the model.
