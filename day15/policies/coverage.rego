package deploy

import rego.v1

# Minimum line or instruction coverage, in percent. Change it here once, for every service.
min_coverage := 80

# Homework Exercise 4: a service listed in data.exceptions uses its own lower threshold
# until the exception's expiry date (midnight UTC at the start of "expires").
# data.exceptions comes from exceptions/data.json (the folder name becomes the data path).
exception_active if {
	ex := data.exceptions[input.service]
	now_ns < time.parse_ns("2006-01-02", ex.expires)
}

required_coverage := data.exceptions[input.service].min_coverage if {
	exception_active
} else := min_coverage

deny contains msg if {
	not input.coverage
	msg := "no coverage figure was supplied; refusing to deploy untested code"
}

deny contains msg if {
	input.coverage < required_coverage
	msg := sprintf("coverage %.1f%% is below the required %d%%", [input.coverage, required_coverage])
}
