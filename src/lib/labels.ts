/** Display labels for database enums that are not statuses. */
export const WAREHOUSE_TYPES: Record<string, string> = {
  cold_storage: "Cold storage",
  distribution_center: "Distribution centre",
  pharmaceutical: "Pharmaceutical",
  food_processing: "Food processing",
  port_terminal: "Port terminal",
  other: "Other",
};

export const ZONE_TYPES: Record<string, string> = {
  room: "Room",
  refrigerated: "Refrigerated",
  freezer: "Freezer",
  zone: "Other zone",
};

export const SENSOR_TYPES: Record<string, string> = {
  temperature: "Temperature",
  humidity: "Humidity",
  temperature_humidity: "Temperature and humidity",
  door: "Door (open / closed)",
  power: "Mains power (on / off)",
  water_leak: "Water leak (wet / dry)",
  multi: "Several values",
};

export const ALERT_TYPES: Record<string, string> = {
  temperature_high: "Temperature too high",
  temperature_low: "Temperature too low",
  humidity_high: "Humidity too high",
  humidity_low: "Humidity too low",
  missing_readings: "Missing readings",
  sensor_offline: "Sensor offline",
  maintenance_due: "Maintenance due",
  maintenance_overdue: "Maintenance overdue",
  trend_warning: "Early warning (trend)",
  door_open: "Door left open",
  power_failure: "Power failure",
  water_leak: "Water detected",
  door_repeated: "Door opened too often",
};

export const INCIDENT_CATEGORIES: Record<string, string> = {
  temperature_excursion: "Temperature excursion",
  humidity_excursion: "Humidity excursion",
  power_failure: "Power failure",
  equipment_failure: "Equipment failure",
  door_left_open: "Door left open",
  sensor_fault: "Sensor fault",
  water_leak: "Water leak",
  handling_error: "Handling error",
  pest_or_hygiene: "Pest or hygiene",
  other: "Other",
};

export const ROOT_CAUSE_CATEGORIES: Record<string, string> = {
  equipment: "Equipment",
  power_supply: "Power supply",
  people: "People or training",
  process: "Process or procedure",
  environment: "Weather or environment",
  supplier: "Supplier or transport",
  sensor_or_data: "Sensor or data",
  unknown: "Not yet known",
};
