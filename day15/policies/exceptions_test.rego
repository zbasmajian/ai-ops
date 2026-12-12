package deploy_test

import rego.v1

import data.deploy

# Homework Exercise 4: an exception lowers the threshold for ONE service, until it expires.
exc := {"hello-java": {"min_coverage": 5, "expires": "2027-01-01"}}

wed_21_2027 := 1799298000000000000 # Wednesday 2027-01-06 21:00 PST: inside the window, after the expiry

java_low := object.union(good, {"service": "hello-java", "coverage": 6.4})

test_exception_applies_before_expiry if {
	# good.now_ns is Wednesday 2026-11-04 21:00 PST: before 2027-01-01
	deploy.allow with input as java_low with data.exceptions as exc
}

test_exception_still_needs_its_own_minimum if {
	not deploy.allow with input as object.union(java_low, {"coverage": 4.0}) with data.exceptions as exc
}

test_exception_ignored_after_expiry if {
	reasons := deploy.decision.reasons with input as object.union(java_low, {"now_ns": wed_21_2027})
		with data.exceptions as exc
	reasons == ["coverage 6.4% is below the required 80%"]
}

test_exception_is_only_for_the_named_service if {
	not deploy.allow with input as object.union(java_low, {"service": "hello-py"}) with data.exceptions as exc
}

test_the_real_exceptions_file_is_loaded if {
	# no "with data.exceptions": this reads exceptions/data.json
	deploy.allow with input as java_low
}
