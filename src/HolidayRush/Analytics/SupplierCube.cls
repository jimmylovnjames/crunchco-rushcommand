/// InterSystems IRIS BI / SCO Analytics Cube for Supplier On-Time Delivery Performance.
Class HolidayRush.Analytics.SupplierCube Extends %DeepSee.CubeDefinition [ DependsOn = SC.Data.SupplyShipment ]
{

Parameter DOMAIN = "HolidayRush";

XData Cube [ XMLNamespace = "http://www.intersystems.com/deepsee" ]
{
<cube name="HolidayRushSupplierOTIF" displayName="Holiday Rush Supplier OTIF" sourceClass="SC.Data.SupplyShipment" countMeasureName="ShipmentCount">
  <dimension name="Supplier" displayName="Supplier">
    <hierarchy name="H1">
      <level name="SupplierId" displayName="Supplier" sourceProperty="supplierId"/>
    </hierarchy>
  </dimension>
  <dimension name="Status" displayName="Shipment Status">
    <hierarchy name="H1">
      <level name="Status" displayName="Status" sourceProperty="status"/>
    </hierarchy>
  </dimension>
  <dimension name="Carrier" displayName="Carrier">
    <hierarchy name="H1">
      <level name="CarrierId" displayName="Carrier" sourceProperty="carrierId"/>
    </hierarchy>
  </dimension>
  <dimension name="DeliveryPerformance" displayName="On-Time Performance">
    <hierarchy name="H1">
      <level name="OnTimeBucket" displayName="Bucket" sourceExpression="##class(HolidayRush.Analytics.SupplierCube).ClassifyShipment(%source.actualTimeOfArrival,%source.committedTimeOfArrival,%source.requestedTimeOfArrival)"/>
    </hierarchy>
  </dimension>
  <measure name="DeliveredCount" displayName="Delivered Shipments" sourceExpression="$Select(%source.actualTimeOfArrival'=&quot;&quot;:1,1:0)" aggregate="SUM"/>
  <measure name="OnTimeCount" displayName="On-Time Shipments" sourceExpression="$Select(##class(HolidayRush.Analytics.SupplierCube).ClassifyShipment(%source.actualTimeOfArrival,%source.committedTimeOfArrival,%source.requestedTimeOfArrival)=&quot;OnTime&quot;:1,1:0)" aggregate="SUM"/>
  <measure name="LateCount" displayName="Late Shipments" sourceExpression="$Select(##class(HolidayRush.Analytics.SupplierCube).ClassifyShipment(%source.actualTimeOfArrival,%source.committedTimeOfArrival,%source.requestedTimeOfArrival)=&quot;Late&quot;:1,1:0)" aggregate="SUM"/>
</cube>
}

ClassMethod ClassifyShipment(actual As %String = "", committed As %String = "", requested As %String = "") As %String
{
    If actual="" Quit "InTransit"
    Set target = $Select(committed'="":committed, 1:requested)
    If target="" Quit "OnTime"
    If actual']target Quit "OnTime"
    Quit "Late"
}

}
