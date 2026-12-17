/// InterSystems IRIS BI / SCO Analytics Cube for Sales Orders and Late Delivery Risk.
Class HolidayRush.Analytics.SalesOrdersCube Extends %DeepSee.CubeDefinition [ DependsOn = SC.Data.SalesOrder ]
{

Parameter DOMAIN = "HolidayRush";

XData Cube [ XMLNamespace = "http://www.intersystems.com/deepsee" ]
{
<cube name="HolidayRushSalesOrders" displayName="Holiday Rush Sales Orders" sourceClass="SC.Data.SalesOrder" countMeasureName="OrderCount">
  <dimension name="Customer" displayName="Customer">
    <hierarchy name="H1">
      <level name="CustomerId" displayName="Customer" sourceProperty="customerId"/>
    </hierarchy>
  </dimension>
  <dimension name="Status" displayName="Order Status">
    <hierarchy name="H1">
      <level name="OrderStatus" displayName="Status" sourceProperty="orderStatus"/>
    </hierarchy>
  </dimension>
  <dimension name="ScheduleRisk" displayName="Schedule Risk">
    <hierarchy name="H1">
      <level name="LateFlag" displayName="Late Status" sourceExpression="##class(HolidayRush.Analytics.SalesOrdersCube).IsOrderLate(%source.orderStatus,%source.requestedDeliveryDate,%source.committedDeliveryDate)"/>
    </hierarchy>
  </dimension>
  <measure name="OrderValue" displayName="Order Value (USD)" sourceProperty="orderValue" aggregate="SUM"/>
</cube>
}

ClassMethod IsOrderLate(status As %String = "", reqDate As %String = "", comDate As %String = "") As %String
{
    Set r = $Extract(reqDate, 1, 10)
    Set c = $Extract(comDate, 1, 10)
    If (status="Open")&&(r'="")&&(r'] "2026-12-10") Quit "Late"
    If (c'="")&&(r'="")&&(c]r) Quit "Late"
    Quit "OnSchedule"
}

}
